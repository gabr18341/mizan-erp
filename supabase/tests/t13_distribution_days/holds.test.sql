-- T013 PR 4a: dsr_07 what stops a cancel and an edit      dsr_08 what a distribution holds: the claim, the invoice, its own rows
create or replace function tests.test_dsr_07_what_stops_a_cancel()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr07@x.test'); v uuid := tests.dsr_ship(r, 0, 6); e uuid := tests.dst_exp(r, '5121', 1000); s jsonb := jsonb_build_array(jsonb_build_array(e, 10, 'value')); d uuid := tests.dst_new(r, v, s); k uuid; st uuid; f text; w text; h jsonb; ed jsonb; want jsonb; b uuid;
begin
  ed := jsonb_build_object('replaces', jsonb_build_object('distribution_id', d, 'reason', 'x'));
  k := tests.clm_new(r, v, '[[1, 1]]'); want := jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'has_claims', 'number', (select number from public.purchase_claims where id = k), 'settled', false)); f := tests.dst_print(r);
  return next is(tests.dst_cerr(r, d), want, 'a later claim stands');
  return next is(tests.dst_err(r, tests.dst_pl(v, s, ed)), want, '... an edit too');
  return next is(tests.dst_print(r), f, 'nothing written');
  st := (tests.clm_settle(r, tests.clm_spl(k, 'rejected')) #>> '{settlement,id}')::uuid;
  return next is(tests.dst_cerr(r, d), jsonb_set(want, '{detail,settled}', 'true'), '... and is settled');
  perform tests.clm_ret(r, tests.clm_rl(v, '[[1, 1]]'));
  return next is(tests.dst_cerr(r, d), jsonb_set(want, '{detail}', (want -> 'detail') || '{"settled": true, "fixed": true}'), '... and a return stands after it: it cannot be cancelled at all');
  -- an earlier claim does not matter
  v := tests.dsr_ship(r, 0, 6); perform tests.clm_new(r, v, '[[1, 1]]'); d := tests.dst_new(r, v, s);
  return next is(tests.dst_cerr(r, d), null, 'a claim before it is no hindrance');
  -- all of it in our truck
  h := tests.dsh_run_truck(r);
  return next is(tests.dst_cerr(r, (h ->> 'd')::uuid) -> 'detail', jsonb_build_object('reason', 'own_transit', 'item_id', h -> 'x'), 'everything we have of the goods is in our own truck');
  -- the branches: the expense's may be stopped, the shipment's not
  b := tests.dst_exp(r, '5122', 20, null, 'b'); d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(b, null, 'value'))); update public.branches set is_active = false where id = tests.tr_k(r, 'b');
  return next is(tests.dst_cerr(r, d), null, 'the expense''s branch is stopped: its mirror is allowed');
  d := tests.dst_new(r, v, s); update public.branches set is_active = false where id = tests.tr_k(r, 'main'); f := tests.dst_print(r);
  return next is(tests.dst_cerr(r, d), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'branch_inactive', 'branch_id', r -> 'main')), 'the shipment''s branch is stopped');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;
create or replace function tests.dsh_run_truck(r jsonb) returns jsonb language plpgsql as $$
declare h jsonb := tests.his_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10]]'); d uuid;
begin d := tests.dst_new(r, (h ->> 'inv')::uuid, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 100), null, 'value'))); h := tests.his_do(h, '["T",0,10]'); return jsonb_build_object('d', d, 'x', h #> '{x,0}'); end $$;

create or replace function tests.test_dsr_08_what_it_holds()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr08@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid := tests.dsr_ship(r, 0, 0); s jsonb := jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 1000), 10, 'value')); k uuid := tests.clm_new(r, v, '[[1, 1]]'); d uuid := tests.dst_new(r, v, s); n uuid; f text; num text;
begin
  select number into num from private.expense_distributions where id = d; f := tests.dst_print(r);
  return next is(tests.clm_cerr(r, k) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'later_distribution', 'number', num)), 'a claim is not cancelled after an expense was spread without its goods');
  return next is(tests.dst_call(r, 'user', format('select public.purchase_invoice_cancel(%L, %L, ''خطأ'')', c, v)) #>> '{detail,errors,0,reason}', 'has_claims', 'the invoice: its own refusals come first');
  return next is(tests.dst_print(r), f, 'nothing written');
  perform tests.dst_cancel(r, d);
  return next is(tests.clm_cerr(r, k), null, 'without the distribution the claim is cancelled');
  d := tests.dst_new(r, v, s); select number into num from private.expense_distributions where id = d; f := tests.dst_print(r);
  return next is(tests.dst_call(r, 'user', format('select public.purchase_invoice_cancel(%L, %L, ''خطأ'')', c, v)) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_expenses', 'numbers', jsonb_build_array(num))), 'the invoice is held');
  return next is(tests.dst_print(r), f, 'nothing written');
  n := tests.lat_note(r, v, '[[1, 10]]');
  return next is(tests.dst_call(r, 'user', format('select public.purchase_invoice_cancel(%L, %L, ''خطأ'')', c, v)) #>> '{detail,errors,0,reason}', 'has_receipts', 'with a receipt too: the receipt first');
  perform tests.lat_rev(r, n); perform tests.dst_cancel(r, d);
  return next is(tests.dst_call(r, 'user', format('select public.purchase_invoice_cancel(%L, %L, ''خطأ'')', c, v)), null, 'free after both');
  return next is(tests.dst_broken(r), null, 'the invariants');
  return next is(tests.rcp_msg(format('update private.expense_distributions set amount_base = 1 where id = %L', d)) || ' ' || tests.rcp_msg(format('delete from private.expense_distribution_sources where distribution_id = %L', d)), 'DOCUMENT_NOT_DRAFT DOCUMENT_NOT_DRAFT', 'a posted one never changes');
end $$;
