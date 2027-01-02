-- T013 PR 5a: what is refused, who may, the same request again, and what leaves the company.
--   frr_01 refusals, nothing written      frr_02 absent, null and false are one: the claim of before      frr_03 the same request again      frr_04 rights and branches; who reads what
--   frr_05 the supplier's statement, the entries' words, the event      frr_06 an expense distributed after the claim; the import mark taken off; two entries of a line, one rounding
--   frr_07 our own truck
create or replace function tests.test_frr_01_refusals()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frr01@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid; l uuid; i uuid; b jsonb; f text; q record;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10))); perform tests.frt_exp(r, v, 50000);
  l := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); i := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 3, 10)))) ->> 'id')::uuid; perform tests.as_postgres();
  b := tests.clm_pl(v, '[[1, 2]]'); f := tests.dst_print(r);
  for q in select * from (values (b || '{"includes_expenses": "true"}', 'VALIDATION_FAILED includes_expenses/invalid', 'a word'), (b || '{"includes_expenses": 1}', 'VALIDATION_FAILED includes_expenses/invalid', 'a number'), (b || '{"includes_expenses": []}', 'VALIDATION_FAILED includes_expenses/invalid', 'a list'),
      (b || '{"includes_expenses": true, "freight": 20, "freight_amount": 20, "expenses": 20, "open_freight": 1}', 'VALIDATION_FAILED expenses/unknown freight/unknown freight_amount/unknown open_freight/unknown', 'the amount of the freight is never sent, under any name'),
      (jsonb_set(b, '{lines,0,freight}', '20') || tests.frt_with(), 'VALIDATION_FAILED 1.freight/unknown', '... nor in a line'),
      (tests.clm_pl(l, '[[1, 99]]', tests.frt_with('{"claim_date": "1999-01-01"}')), 'VALIDATION_FAILED includes_expenses/import_only', 'a purchase that is no import: said alone'), (b || jsonb_build_object('invoice_id', i) || tests.frt_with(), 'VALIDATION_FAILED invoice_id/not_later', 'goods that came in with their invoice'),
      (tests.clm_pl(v, '[[1, 11]]', tests.frt_with()), 'VALIDATION_FAILED 1.qty/exceeds_remaining', 'more than is awaited')) z(p, want, say) loop
    return next is(tests.lat_errs(tests.clm_err(r, q.p)), q.want, q.say);
  end loop;
  return next is(tests.dst_print(r), f, 'nothing was written by any of them');
end $$;

create or replace function tests.test_frr_02_without_it()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frr02@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid; q record; k uuid; got text; a jsonb;
begin
  for q in select * from (values (1, '{}'::jsonb), (2, '{"includes_expenses": null}'), (3, '{"includes_expenses": false}')) z(n, e) order by 1 loop
    v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10))); perform tests.frt_exp(r, v, 50000); perform tests.lat_note(r, v, '[[1, 6]]');
    a := tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]', q.e)); k := (a ->> 'id')::uuid;
    got := concat_ws(' ; ', tests.frt_row(k), tests.clx_e(k), a -> 'includes_expenses', a ->> 'freight_amount', (select string_agg(j, ',' order by j) from audit.log g cross join lateral jsonb_object_keys(g.new_data) j where g.record_id = k and g.action = 'purchase_claim_post'));
    return next is(got, '20.00 + 0.00 = 50000.00 | 20.00 0.00 50000.00 | open f ; 1156:50000.00:0.00,1144:2500.00:0.00,1141:7500.00:0.00,1144:0.00:60000.00 ; false ; 0.00 ; amount,currency,invoice_id,invoice_number,lines', 'the claim of before: ' || q.e::text);
  end loop;
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); return next is(tests.clm_post(r, tests.clm_pl(v, '[[1, 2]]', '{"includes_expenses": false}')) ->> 'amount', '200.00', 'false is no question on a local purchase');
  -- nothing arrived and all of it claimed without the freight: no goods are left for it, and it is a loss (the dialog says so: withOffLoss)
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10))); perform tests.frt_exp(r, v, 50000); k := tests.clm_new(r, v, '[[1, 10]]');
  return next is(tests.clx_e(k), '1156:250000.00:0.00,5113:50000.00:0.00,1144:0.00:300000.00', 'all of it lost and the freight not asked for: 50,000 to the losses');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;

create or replace function tests.test_frr_03_the_same_request()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frr03@x.test'); v uuid; b jsonb; a jsonb; f text;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 10))); perform tests.frt_exp(r, v, 50000);
  b := tests.clm_pl(v, '[[1, 2]]', tests.frt_with('{"outcome": "accepted"}')); a := tests.clm_post(r, b); f := tests.dst_print(r);
  return next is((tests.clm_post(r, b) - 'replayed', tests.dst_print(r)), (a, f), 'the same answer, the freight in it; one claim');
  return next is(tests.lat_errs(tests.clm_err(r, b - 'includes_expenses')), 'VALIDATION_FAILED request_id/conflict', 'without the key it is another request');
  b := tests.clm_pl(v, '[[1, 2]]'); a := tests.clm_post(r, b); f := tests.dst_print(r);
  return next is((tests.clm_post(r, b) - 'replayed', tests.lat_errs(tests.clm_err(r, b || tests.frt_with())), tests.lat_errs(tests.clm_err(r, b || '{"includes_expenses": false}')), tests.dst_print(r)),
    (a, 'VALIDATION_FAILED request_id/conflict'::text, 'VALIDATION_FAILED request_id/conflict'::text, f), 'one kept by the app of before goes again as it was, without the key');
end $$;

create or replace function tests.test_frr_04_who()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.frt_ex1('frr04@x.test'), 'acc', 'accountant'), 'accb', 'accountant', 'b'); c uuid := tests.tr_k(r, 'company'); v uuid; n uuid; b jsonb; f text; u text; o text := ''; h jsonb; own text; his text; rd uuid;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 10))); perform tests.frt_exp(r, v, 50000); b := tests.clm_pl(v, '[[1, 2]]', tests.frt_with());
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["S",0,5],["E",100,"quantity"],["B",0,10,100],["V",0]]'); n := (h #>> '{docs,0,id}')::uuid; f := tests.dst_print(r);
  return next is((tests.clm_err(r, b, 'km_u') ->> 'code', tests.clm_err(r, b, 'cash_u') ->> 'code', tests.clm_err(r, b, 'accb') ->> 'code'), ('INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text, 'BRANCH_OUT_OF_SCOPE'::text), 'not the storekeeper, not the cashier, not another branch''s accountant');
  return next is(tests.dst_print(r), f, 'nothing written');
  -- the right is asked before the invoice is looked for: who may not claim learns nothing of what exists
  foreach u in array array['km_u', 'cash_u'] loop
    return next is((tests.clm_err(r, b || jsonb_build_object('invoice_id', gen_random_uuid()), u), tests.clm_err(r, b, u) ->> 'code'), (tests.clm_err(r, b, u), 'INSUFFICIENT_PERMISSION'::text), u || ': the same refusal for an invoice that is not there');
  end loop;
  foreach u in array array['user', 'acc', 'accb', 'km_u', 'cash_u'] loop
    perform tests.as_user(tests.tr_k(r, u));
    o := o || format('%s %s %s, ', u, (select count(*) from public.purchase_claims where freight_amount > 0), (select count(*) from public.item_value_shifts where source_id = n)); perform tests.as_postgres();
  end loop;
  return next is(o, 'user 1 1, acc 1 1, accb 0 0, km_u 0 0, cash_u 0 0, ', 'who reads the freight of a claim, and the trace of an undone receipt: costs and the branch');
  perform tests.rca_cut(c, 30); return next is(tests.clm_post(r, b, 'acc') ->> 'freight_amount', '4.00', 'the accountant claims it');
  -- the log: the freight stands in the event, for who sees costs alone
  perform tests.rca_cut(c, 10); rd := tests.aud_reader(c, 'frr04r@x.test', array['inventory.cost.view']);
  select tests.leak_text(string_agg(y::text, ' ')) into own from tests.aud_walk(tests.tr_k(r, 'user'), c, '{"view": "operations"}'::jsonb) y; select tests.leak_text(string_agg(y::text, ' ')) into his from tests.aud_walk(rd, c, '{"view": "operations"}'::jsonb) y;
  return next is((strpos(own, '"freight_amount": 4.00') > 0, strpos(coalesce(his, ''), 'CLM-'), strpos(coalesce(his, ''), 'freight_amount')), (true, 0, 0), 'the log: the owner reads the freight, who does not see costs reads nothing of it');
end $$;

create or replace function tests.test_frr_05_what_leaves()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('frr05@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid := tests.tr_k(r, 'k2'); st jsonb; a jsonb; x text; w text;
begin
  a := tests.clm_settle(r, tests.clm_spl(k, 'accepted', 109.30, '{"supplier_ref": "CN-9"}')); perform tests.clm_settle(r, tests.clm_spl(k, 'rejected'));
  perform tests.as_user(tests.tr_k(r, 'user')); st := public.supplier_statement(c, tests.tr_k(r, 's2')); perform tests.as_postgres();
  return next is((select string_agg(regexp_replace(y ->> 'description', '[0-9]{6}', '#', 'g') || ' = ' || trim_scale(coalesce((y ->> 'credit')::numeric, 0) - coalesce((y ->> 'debit')::numeric, 0)), ', ' order by (y ->> 'credit')::numeric desc) from jsonb_array_elements(st -> 'rows') y),
    'فاتورة مشتريات PUR-MAIN-# = 3000, إشعار دائن PRT-MAIN-# - مطالبة CLM-MAIN-# - فاتورة PUR-MAIN-# - CN-9 = -109.3', 'his statement: numbers, his own reference and the total he accepted');
  x := st::text;
  return next is((select string_agg(p, ', ') from unnest(array['29.89', '29.73', '0.16', '74720', '74,720', '274725', '273250', '1475', 'شحن', 'مصاريف', 'freight', 'شركة الشحن', (select number from public.purchase_claims where id = tests.tr_k(r, 'k1'))]) p where strpos(x, p) > 0), null, '... no freight, no pounds of ours, no other payee, nothing of a claim he has not answered');
  select string_agg(distinct regexp_replace(e.description, '[0-9]{6}', '#', 'g'), ' | ' order by regexp_replace(e.description, '[0-9]{6}', '#', 'g')), string_agg(distinct coalesce(l.memo = e.description, false)::text, ',') into x, w
    from public.journal_entries e join public.journal_lines l on l.entry_id = e.id where e.company_id = c and e.source_type in ('purchase_claim', 'purchase_claim_loss') or e.source_id = (a #>> '{settlement,purchase_return_id}')::uuid;
  return next is((x, w), ('إشعار دائن PRT-MAIN-# - مطالبة CLM-MAIN-# - فاتورة PUR-MAIN-# - CN-9 | مطالبة CLM-MAIN-# - فاتورة PUR-MAIN-# | مطالبة رفضها المورد CLM-MAIN-# - فاتورة PUR-MAIN-#'::text, 'true'::text), 'the entries say what they said before, and no memo is added');
  return next is((select new_data - 'invoice_id' - 'invoice_number' from audit.log where record_id = k and action = 'purchase_claim_post'), '{"lines": 1, "amount": 109.89, "currency": "USD", "freight_amount": 29.89}'::jsonb, 'the event of the claim: the whole, and its freight');
  return next is((select new_data ? 'freight_amount' from audit.log where record_id = tests.tr_k(r, 'k1') and action = 'purchase_claim_post'), false, '... which a claim without it does not name');
end $$;

create or replace function tests.test_frr_06_around_it()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frr06@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid; k uuid; d uuid; p jsonb; f text; n text;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10))); perform tests.frt_exp(r, v, 50000); perform tests.lat_note(r, v, '[[1, 6]]'); k := tests.clm_new(r, v, '[[1, 4]]', tests.frt_with());
  return next is(tests.frt_row(k), '40.00 + 8.00 = 120000.00 | 48.00 8.00 120000.00 | open t', 'four of ten, 20,000 of their freight');
  f := tests.frt_row(k); d := tests.frt_exp(r, v, 1000);
  return next is((tests.frt_row(k), tests.dst_e(d)), (f, '1141:1000.00:0.00,5121:0.00:1000.00'::text), 'an expense distributed later: none of it enters the claim');
  select number into n from private.expense_distributions where id = d;
  return next is(tests.clm_cerr(r, k) #> '{detail,errors,0}', jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'later_distribution', 'number', n), '... and the claim waits for its cancel');
  return next is(tests.dst_cerr(r, (select id from private.expense_distributions where company_id = tests.tr_k(r, 'company') and id <> d)) #>> '{detail,reason}', 'has_claims', 'the distribution that the claim asks for is held');
  -- the mark of the import taken off: the claim keeps its figures, he still answers it; a new one is refused
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 10, 10))); perform tests.frt_exp(r, v, 50000); k := tests.clm_new(r, v, '[[1, 4]]', tests.frt_with()); f := tests.frt_row(k);
  return next is(tests.imp_set(r, v, '{"is_import": false}'), null, 'the mark is taken off'); perform tests.as_postgres();
  return next is((tests.frt_row(k), tests.lat_errs(tests.clm_err(r, tests.clm_pl(v, '[[1, 1]]', tests.frt_with())))), (f, 'VALIDATION_FAILED includes_expenses/import_only'::text), '... the claim keeps its freight, a new one may not ask');
  return next is(tests.clm_settle(r, tests.clm_spl(k, 'accepted')) ->> 'status', 'settled', '... and he still answers it');
  -- several entries: the freight is rounded once, of the sum: three times 1.004 dollars are 3.01
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 1, 10), tests.pin_l(tests.tr_k(r, 'a'), 1, 10), tests.pin_l(x, 1, 10))); perform tests.frt_exp(r, v, 7530); p := tests.clm_post(r, tests.clm_pl(v, '[[1, 1], [2, 1, {"reason": "damaged"}], [3, 1]]', tests.frt_with()));
  return next is((p ->> 'freight_amount', tests.clx_e((p ->> 'id')::uuid)), ('3.01'::text, '1156:82525.00:0.00,5515:5.00:0.00,1144:0.00:82530.00'::text), 'three lines of 2,510 pounds: 3.01 dollars, one rounding');
  return next is((tests.dst_broken(r), tests.late_broken(r)), (null::text, null::text), 'the invariants');
end $$;

create or replace function tests.test_frr_07_our_truck()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('frr07@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid; n uuid; k uuid; t uuid; f text; g text;
begin
  v := tests.frt_buy(r, jsonb_build_array(tests.pin_l(x, 12, 10))); perform tests.frt_exp(r, v, 60000); n := tests.lat_note(r, v, '[[1, 10]]');
  t := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(x, tests.tr_k(r, 'piece'), 9))); perform public.stock_transfer_send(tests.tr_k(r, 'company'), t); perform tests.as_postgres();
  f := tests.frt_4(r) || ' ' || tests.lat_fig(r); k := tests.clm_new(r, v, '[[1, 2]]', tests.frt_with());
  return next is(tests.clx_e(k), '1156:60000.00:0.00,1144:0.00:60000.00', 'nine of ten in our own truck: the claim puts nothing on stock');
  perform tests.clm_cancel(r, k); return next is(tests.frt_4(r) || ' ' || tests.lat_fig(r), f, '... so it is cancelled while they travel: as before it');
  k := tests.clm_new(r, v, '[[1, 2]]'); g := tests.dst_print(r);
  return next is((tests.clm_cerr(r, k) #>> '{detail,reason}', tests.dst_print(r)), ('own_transit'::text, g), 'without its freight it did, and waits for the truck');
  return next is(tests.lat_rerr(r, n) #>> '{detail,reason}', 'consumed', 'the receipt cannot be undone: they are not there');
  return next is((tests.dst_broken(r), tests.late_broken(r)), (null::text, null::text), 'the invariants');
end $$;
