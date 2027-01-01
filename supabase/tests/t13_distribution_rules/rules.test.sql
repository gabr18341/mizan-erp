-- T013 PR 4a: what a distribution refuses (each refusal with «nothing written»), its days, its replay, who may, what it holds.
--   dsr_01 shape      dsr_02 the invoice      dsr_03 the expenses      dsr_04 the ways of sharing      dsr_05 the days      dsr_06 the replay (dsr_07, 08: t13_distribution_days)
-- the refusals of a payload, in short
create or replace function tests.dsr_e(r jsonb, p jsonb, p_user text default 'user') returns jsonb language sql as $$ select coalesce(q.e #> '{detail,errors}', to_jsonb(q.e ->> 'code')) from (select tests.dst_err(r, p, p_user) as e) q $$;

create or replace function tests.test_dsr_01_shape()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr01@x.test'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 100); p jsonb := tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 40, 'value'))); f text; q record; l uuid := tests.rcp_line(v, 1);
begin
  f := tests.dst_print(r);
  for q in select * from (values
      ('[]'::jsonb, 'distribution/invalid'), (p || '{"port": 1}', 'port/unknown'), (p - 'request_id', 'request_id/required'), (p || '{"request_id": "x"}', 'request_id/invalid'), (p || '{"invoice_id": 5}', 'invoice_id/invalid'),
      (p || '{"receipt_note_id": "x"}', 'receipt_note_id/invalid'), (p || '{"distribution_date": "2027-02-31"}', 'distribution_date/invalid'), (p || '{"distribution_date": 7}', 'distribution_date/invalid'), (p || '{"notes": 7}', 'notes/invalid'),
      (p || jsonb_build_object('notes', repeat('س', 401)), 'notes/too_long'), (p || '{"sources": []}', 'sources/invalid'), (p || '{"sources": {}}', 'sources/invalid'), (p || jsonb_build_object('sources', (select jsonb_agg(p #> '{sources,0}') from generate_series(1, 51))), 'sources/invalid'),
      (p || '{"weights": {}}', 'weights/invalid'), (p || jsonb_build_object('weights', jsonb_build_array(jsonb_build_object('invoice_line_id', l, 'weight_kg', 0))), 'weights/invalid'), (p || jsonb_build_object('weights', jsonb_build_array(jsonb_build_object('invoice_line_id', l, 'weight_kg', 1.1234567))), 'weights/invalid'),
      (p || jsonb_build_object('weights', jsonb_build_array(jsonb_build_object('invoice_line_id', gen_random_uuid(), 'weight_kg', 1))), 'weights/invalid'), (p || '{"replaces": 1}', 'replaces/invalid'), (p || jsonb_build_object('replaces', jsonb_build_object('distribution_id', v)), 'reason/required'),
      (p || jsonb_build_object('replaces', jsonb_build_object('distribution_id', v, 'reason', repeat('س', 401))), 'reason/too_long'), (jsonb_set(p, '{sources,0}', '7'), '1.sources/invalid'), (jsonb_set(p, '{sources,0,kind}', '7'), '1.sources/unknown'),
      (jsonb_set(p, '{sources,0,journal_line_id}', '"x"'), '1.sources/not_found'), (jsonb_set(p, '{sources,0,basis}', '"volume"'), '1.sources/invalid'), (jsonb_set(p, '{sources,0,basis}', '"manual"'), '1.sources/invalid'), (jsonb_set(p, '{sources,0,shares}', '[]'), '1.sources/invalid'),
      (jsonb_set(p, '{sources,0,amount_base}', '0'), '1.sources/invalid_amount'), (jsonb_set(p, '{sources,0,amount_base}', '-5'), '1.sources/invalid_amount'), (jsonb_set(p, '{sources,0,amount_base}', '1.001'), '1.sources/invalid_amount'), (jsonb_set(p, '{sources,0,amount_base}', '"5x"'), '1.sources/invalid_amount'),
      (jsonb_set(p, '{sources,0}', (p #> '{sources,0}') || jsonb_build_object('basis', 'manual', 'shares', jsonb_build_array(jsonb_build_object('invoice_line_id', l, 'amount', -40)))), '1.sources/invalid_amount')) z(x, want) loop
    return next is(tests.lat_errs(tests.dst_err(r, q.x)), 'VALIDATION_FAILED ' || q.want, q.want);
  end loop;
  return next is(tests.lat_errs(tests.dst_err(r, null)), 'VALIDATION_FAILED distribution/invalid', 'nothing at all');
  return next is(tests.dst_err(r, p || jsonb_build_object('invoice_id', gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'no such invoice');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

create or replace function tests.test_dsr_02_the_invoice()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr02@x.test'); o jsonb := tests.dst_co('dsr02o@x.test'); x uuid := tests.tr_k(r, 'x'); e uuid := tests.dst_exp(r, '5121', 100); s jsonb := jsonb_build_array(jsonb_build_array(e, 40, 'value')); d uuid; n uuid; i uuid; g uuid; v uuid; f text; b uuid;
begin
  d := (tests.pin_save(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 1, 1)))) ->> 'id')::uuid; i := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 1)))) ->> 'id')::uuid;
  g := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 1, 1))); perform tests.pin_cancel(r, 'user', g); perform tests.as_postgres(); v := tests.dsr_ship(r); n := tests.lat_note(r, tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 1, 1))), '[[1, 1]]');
  f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(d, s)), '[{"field": "invoice_id", "code": "not_posted", "status": "draft"}]'::jsonb, 'a draft');
  return next is(tests.dsr_e(r, tests.dst_pl(g, s)), '[{"field": "invoice_id", "code": "not_posted", "status": "cancelled"}]'::jsonb, 'a cancelled one');
  return next is(tests.dsr_e(r, tests.dst_pl(i, s)), '[{"field": "invoice_id", "code": "immediate"}]'::jsonb, 'received at once');
  return next is(tests.dsr_e(r, tests.dst_pl(v, s, jsonb_build_object('receipt_note_id', n))), '[{"field": "receipt_note_id", "code": "not_found"}]'::jsonb, 'a note of another purchase');
  return next is(tests.dsr_e(o, tests.dst_pl(v, s)), '"NOT_FOUND"'::jsonb, 'an invoice of another company');
  return next is(tests.dsr_e(o, tests.dst_pl(tests.dsr_ship(o), s)), '[{"field": "sources", "line": 1, "code": "not_found"}]'::jsonb, 'an expense of another company');
  return next is(tests.dst_print(r), f, 'nothing written');
  update public.branches set is_active = false where id = tests.tr_k(r, 'main'); f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, s)), '[{"field": "invoice_id", "code": "branch_inactive"}, {"field": "sources", "line": 1, "code": "branch_inactive"}]'::jsonb, 'its branch is stopped, and the expense''s: both are said');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

create or replace function tests.test_dsr_03_the_expenses()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr03@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid := tests.dsr_ship(r); a uuid := tests.dst_exp(r, '5121', 100); b uuid := tests.dst_exp(r, '5122', 50, null, 'b'); gone uuid := tests.dst_exp(r, '5121', 30); cr uuid; lo uuid; sys uuid; f text; u uuid; q record;
begin
  perform tests.dst_call(r, 'user', format('select public.journal_reverse(%L, %L, ''خطأ'')', c, (select entry_id from public.journal_lines where id = gone)));
  cr := tests.dst_lid(tests.dst_jv(r, '[["1111", 10], ["5121", -10]]'), '5121'); lo := tests.dst_exp(r, '5222', 10);
  sys := tests.dst_lid(tests.jv_post(c, jsonb_build_array(tests.jv_line(tests.dst_acc(r, '5121'), 'debit', 10), tests.jv_line(tests.dst_acc(r, '1111'), 'credit', 10))), '5121');
  u := tests.create_user('dsr03m@x.test'); perform tests.add_member(c, u, 'branch_manager', array[(select code from public.branches where id = tests.tr_k(r, 'main'))]); r := r || jsonb_build_object('mm', u);
  f := tests.dst_print(r);
  for q in select * from (values ('not_posted', gone), ('not_import_account', cr), ('not_import_account', lo), ('not_import_account', sys), ('not_found', gen_random_uuid())) z(want, id) loop
    return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(q.id, null, 'value')))), jsonb_build_array(jsonb_build_object('field', 'sources', 'line', 1, 'code', q.want)), q.want);
  end loop;
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(b, null, 'value'))), 'mm'), '[{"field": "sources", "line": 1, "code": "not_found"}]'::jsonb, 'an expense of a branch he cannot reach: as one that is not there');
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(a, 10, 'value'), jsonb_build_array(lo, 1, 'value'), jsonb_build_array(a, 10, 'quantity'), jsonb_build_array(b, 50.01, 'value')))),
    '[{"field": "sources", "line": 2, "code": "not_import_account"}, {"field": "sources", "line": 3, "code": "duplicate"}, {"field": "sources", "line": 4, "code": "exceeds_remaining", "remaining": 50}]'::jsonb, 'all of them are said together');
  return next is(tests.dst_print(r), f, 'nothing written');
  update public.branches set is_active = false where id = tests.tr_k(r, 'b');
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(b, null, 'value')))), '[{"field": "sources", "line": 1, "code": "branch_inactive"}]'::jsonb, 'an expense of a stopped branch');
  -- pin 8: the dip in the middle
  perform tests.dst_exp(r, '5124', 100, tests.dd_today() - 10); perform tests.dst_jv(r, '[["1111", 100], ["5124", -100]]', tests.dd_today() - 6); perform tests.dst_exp(r, '5124', 100, tests.dd_today() - 2);
  select l.id into a from public.journal_lines l where l.account_id = tests.dst_acc(r, '5124') and l.debit > 0 order by l.entry_date limit 1; v := tests.dsr_ship(r, 10); f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(a, null, 'value')), jsonb_build_object('distribution_date', tests.dd_today() - 8))), '[{"field": "sources", "line": 1, "code": "exceeds_balance", "account": "5124", "balance": 0}]'::jsonb, 'pin 8: eight days ago: the account was empty two days later');
  return next is(tests.dst_print(r), f, 'nothing written');
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(a, null, 'value')), jsonb_build_object('distribution_date', tests.dd_today() - 2));
  return next is((tests.dst_low(r, '5124', tests.dd_today() - 2), tests.dst_broken(r)), (0::numeric, null::text), 'two days ago: accepted');
end $$;

create or replace function tests.test_dsr_04_ways()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr04@x.test'); x uuid := tests.tr_k(r, 'x'); a uuid := tests.tr_k(r, 'a'); v uuid; e uuid := tests.dst_exp(r, '5122', 100000); d jsonb; f text; l1 uuid; l2 uuid; l3 uuid;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(a, 5, 0), tests.pin_l(x, 3, 10))); l1 := tests.rcp_line(v, 1); l2 := tests.rcp_line(v, 2); l3 := tests.rcp_line(v, 3);
  f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 90, 'weight')))), jsonb_build_array(jsonb_build_object('field', 'weights', 'code', 'weight_required', 'invoice_line_id', l1, 'item', (select name_ar from public.items where id = x)),
    jsonb_build_object('field', 'weights', 'code', 'weight_required', 'invoice_line_id', l2, 'item', (select name_ar from public.items where id = a)), jsonb_build_object('field', 'weights', 'code', 'weight_required', 'invoice_line_id', l3, 'item', (select name_ar from public.items where id = x))), 'by weight: every line without one is named');
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 90, 'manual', jsonb_build_object('shares', jsonb_build_array(jsonb_build_object('invoice_line_id', l1, 'amount', 80))))))), '[{"field": "sources", "line": 1, "code": "sum_mismatch", "sum": 80, "amount": 90}]'::jsonb, 'by hand: the parts are not the whole');
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 90, 'manual', jsonb_build_object('shares', jsonb_build_array(jsonb_build_object('invoice_line_id', e, 'amount', 90))))))), '[{"field": "sources", "line": 1, "code": "share_line"}]'::jsonb, '... a line of no such shipment');
  return next is(tests.dst_print(r), f, 'nothing written');
  update public.items set weight_kg = 2 where id = x;
  d := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 100, 'weight')), jsonb_build_object('weights', jsonb_build_array(jsonb_build_object('invoice_line_id', l2, 'weight_kg', 14)))));
  return next is((select jsonb_agg(y -> 'amount') from jsonb_array_elements(d -> 'lines') y), '[50, 35, 15]'::jsonb, 'by weight: the item''s (20 and 6 kg), and what was typed for the whole line (14)');
  return next is((select jsonb_agg(weight_kg order by line_id = l1 desc, line_id = l2 desc) from public.purchase_line_receipts where invoice_id = v), '[null, 14.000000, null]'::jsonb, '... which is kept with the line');
  update public.items set weight_kg = 20 where id = a;
  d := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 100, 'weight'))));
  return next is((select jsonb_agg(y -> 'amount') from jsonb_array_elements(d -> 'lines') y), '[50, 35, 15]'::jsonb, '... and outranks a later correction of the item');
  d := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 90, 'manual', jsonb_build_object('shares', jsonb_build_array(jsonb_build_object('invoice_line_id', l2, 'amount', 90)))))));
  return next is(d -> 'lines', jsonb_build_array(jsonb_build_object('invoice_line_id', l2, 'amount', 90.00)), 'by hand: all of it on the free goods');
  -- the piastres left: 100.00 over 10, 5, 3 by quantity = 55.555.., 27.777.., 16.666..
  d := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 100, 'quantity'))));
  return next is((select jsonb_agg(y -> 'amount') from jsonb_array_elements(d -> 'lines') y), '[55.55, 27.78, 16.67]'::jsonb, 'the piastres left go to the largest fractions');
  d := tests.dst_post(r, tests.dst_pl(tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 1, 7), tests.pin_l(x, 1, 7), tests.pin_l(x, 1, 7))), jsonb_build_array(jsonb_build_array(e, 0.02, 'value'))));
  return next is((select jsonb_agg(y -> 'amount') from jsonb_array_elements(d -> 'lines') y), '[0.01, 0.01, 0.00]'::jsonb, '... equal ones in the lines'' order');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(a, 5, 0))); perform tests.clm_new(r, v, '[[1, 10]]');
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 5, 'value')))), '[{"field": "sources", "line": 1, "code": "no_basis"}]'::jsonb, 'only free goods are kept: no value to share by');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_dsr_05_the_days()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr05@x.test'); c uuid := tests.tr_k(r, 'company'); t date := tests.dd_today(); v uuid := tests.dsr_ship(r, 12); w uuid := tests.dsr_ship(r, 12); z uuid; e uuid := tests.dst_exp(r, '5121', 100, t - 10); g uuid := tests.dst_exp(r, '5121', 100, t - 12); s jsonb := jsonb_build_array(jsonb_build_array(g, 10, 'value')); f text; d uuid; n uuid; k uuid; num text;
begin
  select number into num from public.journal_entries x join public.journal_lines l on l.entry_id = x.id where l.id = e;
  f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, s, jsonb_build_object('distribution_date', t + 1))), '[{"field": "distribution_date", "code": "future"}]'::jsonb, 'tomorrow');
  return next is(tests.dsr_e(r, tests.dst_pl(tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, 1)), jsonb_build_object('invoice_date', t - 5)), s, jsonb_build_object('distribution_date', t - 6))) #> '{0}', jsonb_build_object('field', 'distribution_date', 'code', 'before_invoice', 'invoice_date', t - 5), 'before the invoice');
  f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(g, 10, 'value'), jsonb_build_array(e, 10, 'value')), jsonb_build_object('distribution_date', t - 11))), jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'before_expense', 'date', t - 10, 'number', num)), 'before one of its expenses');
  return next is(tests.dst_print(r), f, 'nothing written');
  -- an expense taken back today from one shipment is not given to another before today
  d := tests.dst_new(r, w, jsonb_build_array(jsonb_build_array(e, null, 'value')), jsonb_build_object('distribution_date', t - 9)); perform tests.dst_cancel(r, d); f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, null, 'value')), jsonb_build_object('distribution_date', t - 1))), jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'before_cancel', 'date', t, 'number', num)), 'a cancelled distribution of the same expense, on another invoice');
  return next is(tests.dsr_e(r, tests.dst_pl(w, s, jsonb_build_object('distribution_date', t - 1))), jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'before_cost_change', 'date', t)), 'a cancelled distribution of the same shipment');
  return next is(tests.dst_print(r), f, 'nothing written');
  -- a later receipt; a distribution; a receipt taken back
  z := tests.dsr_ship(r, 12, 4); n := tests.lat_note(r, z, '[[1, 3]]', jsonb_build_object('note_date', t - 7)); f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(z, s, jsonb_build_object('distribution_date', t - 8))), jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'before_receipt', 'note_date', t - 7, 'number', (select number from public.receipt_notes where id = n))), 'before the last receipt');
  return next is(tests.dst_print(r), f, 'nothing written');
  d := tests.dst_new(r, z, s, jsonb_build_object('distribution_date', t - 6)); f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(z, s, jsonb_build_object('distribution_date', t - 7))) #>> '{0,code}', 'before_cost_change', 'before another distribution of the shipment');
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, z, '[[1, 1]]', jsonb_build_object('note_date', t - 7))) #> '{detail,errors,0}', jsonb_build_object('field', 'note_date', 'code', 'before_cost_change', 'date', t - 6, 'what', 'cost'), 'a receipt is not dated before it either, and is told «cost» alone');
  return next is(tests.clm_err(r, tests.clm_pl(z, '[[1, 1]]', jsonb_build_object('claim_date', t - 7))) #>> '{detail,errors,0,code}', 'before_cost_change', '... nor a claim');
  return next is(tests.clm_rerr(r, tests.clm_rl(z, '[[1, 1]]', jsonb_build_object('return_date', t - 7))) #>> '{detail,errors,0,reason}', 'before_cost_change', '... nor a return');
  return next is(tests.clm_rerr(r, jsonb_build_object('invoice_id', z, 'kind', 'price_credit', 'amount', 1, 'return_date', t - 7)) #>> '{detail,errors,0,reason}', 'before_cost_change', '... nor a price credit');
  return next is(tests.dsr_e(r, tests.dst_pl(z, s, jsonb_build_object('distribution_date', t - 1, 'replaces', jsonb_build_object('distribution_id', d, 'reason', 'x')))), '[{"field": "distribution_date", "code": "edit_today"}]'::jsonb, 'an edit: today only');
  return next is(tests.dst_print(r), f, 'nothing written');
  perform tests.dst_cancel(r, d); f := tests.dst_print(r);
  return next is(tests.lat_nerr(r, 'user', tests.lat_np(r, z, '[[1, 1]]', jsonb_build_object('note_date', t - 1))) #>> '{detail,errors,0,date}', t::text, 'cancelled today: a receipt is not dated before today');
  return next is((tests.dst_low(r, '1144') >= 0, tests.dst_low(r, '5121') >= 0, tests.dst_broken(r)), (true, true, null::text), '1144 and 5121 were below zero on no day; the invariants');
  -- a closed day, judged last
  update public.fiscal_periods set status = 'closed', closed_at = now(), closed_by = tests.tr_k(r, 'user') where company_id = c and end_date < t - 2;
  update public.fiscal_periods set status = 'closed', closed_at = now(), closed_by = tests.tr_k(r, 'user') where company_id = c and start_date <= t and end_date >= t;
  return next is(tests.dsr_e(r, tests.dst_pl(v, s)), '[{"field": "distribution_date", "code": "period_closed", "first_open": null}]'::jsonb, 'today closed: no open day until today, though next month is open');
end $$;
create or replace function tests.test_dsr_05b_a_closed_month()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr05b@x.test'); c uuid := tests.tr_k(r, 'company'); y int := extract(year from tests.dd_today())::int - 1; v uuid; s jsonb; d uuid; f text;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', make_date(y, 3, 5))); perform tests.lat_note(r, v, '[[1, 10]]', jsonb_build_object('note_date', make_date(y, 3, 5)));
  s := jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 100, make_date(y, 3, 6)), null, 'value'));
  update public.fiscal_periods set status = 'closed', closed_at = now(), closed_by = tests.tr_k(r, 'user') where company_id = c and start_date in (make_date(y, 3, 1), make_date(y, 4, 1)); f := tests.dst_print(r);
  return next is(tests.dsr_e(r, tests.dst_pl(v, s, jsonb_build_object('distribution_date', make_date(y, 3, 10)))), jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'period_closed', 'first_open', make_date(y, 5, 1))), 'March and April closed: 1 May');
  return next is(tests.dsr_e(r, tests.dst_pl(v, s, jsonb_build_object('distribution_date', make_date(y, 3, 5)))) #>> '{0,code}', 'before_expense', 'what else is wrong comes first');
  return next is(tests.dst_print(r), f, 'nothing written');
  d := tests.dst_new(r, v, s, jsonb_build_object('distribution_date', make_date(y, 5, 1)));
  update public.fiscal_periods set status = 'closed', closed_at = now(), closed_by = tests.tr_k(r, 'user') where company_id = c and start_date <= tests.dd_today() and end_date >= tests.dd_today(); f := tests.dst_print(r);
  return next is(tests.dst_cerr(r, d) ->> 'code', 'PERIOD_CLOSED', 'today closed: no cancel');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

create or replace function tests.test_dsr_06_the_replay()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr06@x.test'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 100); p jsonb := tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 40, 'value'))); a jsonb; f text; q uuid := gen_random_uuid(); ed jsonb; b jsonb; k uuid := gen_random_uuid(); d2 uuid;
begin
  a := tests.dst_post(r, p); f := tests.dst_print(r);
  return next is(tests.dst_post(r, p), a || '{"replayed": true}', 'the same again: the same answer, one document');
  return next is(tests.dst_err(r, p, 'mgr_u'), '{"code": "DUPLICATE", "detail": {"field": "request_id"}}'::jsonb, 'another person with that id');
  return next is(tests.dsr_e(r, jsonb_set(p, '{sources,0,amount_base}', '41')), '[{"field": "request_id", "code": "conflict"}]'::jsonb, 'that id with something else');
  return next is(tests.dst_cerr(r, (a ->> 'id')::uuid, 'user', 'خطأ', (p ->> 'request_id')::uuid) #>> '{detail,errors,0,code}', 'conflict', 'the id of a post is no cancel''s');
  ed := tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 70, 'value')), jsonb_build_object('replaces', jsonb_build_object('distribution_id', a -> 'id', 'reason', 'المبلغ 70')));
  return next is(tests.dst_print(r), f, 'nothing written');
  b := tests.dst_post(r, ed); f := tests.dst_print(r);
  return next is(tests.dst_post(r, ed), b || '{"replayed": true}', 'an edit sent again');
  return next is(tests.dst_err(r, ed || jsonb_build_object('request_id', gen_random_uuid())), '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "cancelled"}}'::jsonb, 'an edit of one that no longer stands');
  return next is(tests.dst_err(r, ed || jsonb_build_object('request_id', gen_random_uuid(), 'sources', '[{"journal_line_id": "00000000-0000-0000-0000-000000000000", "basis": "value"}]'::jsonb, 'invoice_id', tests.dsr_ship(r))) ->> 'code', 'NOT_FOUND', '... of another shipment: before any other refusal');
  return next is(tests.dst_err(r, jsonb_set(ed || jsonb_build_object('request_id', gen_random_uuid()), '{replaces,distribution_id}', to_jsonb(gen_random_uuid()))) ->> 'code', 'NOT_FOUND', '... of none');
  f := tests.dst_print(r);
  return next is(tests.lat_errs(tests.dst_cerr(r, (b ->> 'id')::uuid, 'user', '  ', null)), 'VALIDATION_FAILED request_id/required reason/required', 'a cancel without an id or a reason');
  return next is(tests.lat_errs(tests.dst_cerr(r, (b ->> 'id')::uuid, 'user', repeat('س', 401))), 'VALIDATION_FAILED reason/too_long', '... a reason too long');
  return next is(tests.dst_cerr(r, gen_random_uuid()) ->> 'code', 'NOT_FOUND', '... of none');
  return next is(tests.dst_print(r), f, 'nothing written');
  a := tests.dst_cancel(r, (b ->> 'id')::uuid, 'user', 'خطأ', q); d2 := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 5, 'value'))); f := tests.dst_print(r);
  return next is(tests.dst_cancel(r, (b ->> 'id')::uuid, 'user', ' خطأ ', q), a || '{"replayed": true}', 'the cancel again');
  return next is(tests.dst_cerr(r, (b ->> 'id')::uuid, 'user', 'سبب آخر', q) #>> '{detail,errors,0,code}', 'conflict', '... with another reason');
  return next is(tests.dst_cerr(r, d2, 'user', 'خطأ', q) #>> '{detail,errors,0,code}', 'conflict', '... of another distribution');
  return next is(tests.dst_cerr(r, (b ->> 'id')::uuid, 'mgr_u', 'خطأ', q) ->> 'code', 'DUPLICATE', '... by another person');
  return next is(tests.dst_cerr(r, (b ->> 'id')::uuid, 'user', 'خطأ', k), '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "cancelled"}}'::jsonb, '... anew');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

