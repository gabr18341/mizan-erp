-- T013 PR 3, fix round 1: no balance of a past day goes below zero; one id cancels one thing; the input tax goes back to the account it came from; the cost view on the four calls.
--   clg_01 an answer after a cancelled answer (1156)      clg_02 a price credit and a return after a receipt or a claim was cancelled (1144)
--   clg_03 the ids of the two cancels                     clg_04 the tax's own account      clg_05 the right to return without the right to see costs
-- the lowest balance of an account over all days
create or replace function tests.clg_low(r jsonb, p_key text)
returns numeric language sql stable as $$
  select trim_scale(min(q.b)) from (select sum(sum(l.debit - l.credit)) over (order by e.entry_date) as b from public.journal_lines l join public.journal_entries e on e.id = l.entry_id join public.accounts a on a.id = l.account_id
    where l.company_id = tests.tr_k(r, 'company') and a.system_key = p_key group by e.entry_date) q $$;
create or replace function tests.test_clg_01_an_answer_after_a_cancelled_one()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clg01@x.test'); d date := tests.dd_today(); v uuid; k uuid; k2 uuid; s uuid; f text; o text;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100)), jsonb_build_object('invoice_date', d - 20)); perform tests.lat_note(r, v, '[[1, 7]]', jsonb_build_object('note_date', d - 18));
  k2 := tests.clm_new(r, v, '[[1, 1]]', jsonb_build_object('claim_date', d - 15));
  foreach o in array array['accepted', 'rejected'] loop
    k := tests.clm_new(r, v, '[[1, 1]]', jsonb_build_object('claim_date', d - 15));
    s := (tests.clm_settle(r, tests.clm_spl(k, o, 100, jsonb_build_object('settle_date', d - 10))) #>> '{settlement,id}')::uuid; perform tests.clm_scancel(r, s); f := tests.clm_print(r);
    return next is(tests.clm_serr(r, tests.clm_spl(k, 'accepted', 100, jsonb_build_object('settle_date', d - 8))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('field', 'settle_date', 'code', 'before_cancel', 'date', d)), 'the last answer, ' || o || ', stood until today: the next is not dated before');
    return next is(tests.lat_errs(tests.clm_serr(r, tests.clm_spl(k, 'rejected', 5, jsonb_build_object('settle_date', d - 1)))), 'VALIDATION_FAILED settle_date/before_cancel', '... a refusal of a part neither');
    return next is(tests.clm_print(r), f, 'nothing written');
    perform tests.clm_settle(r, tests.clm_spl(k, 'accepted', 100, jsonb_build_object('settle_date', d)));
  end loop;
  perform tests.clm_settle(r, tests.clm_spl(k2, 'accepted', 100, jsonb_build_object('settle_date', d - 8)));
  return next is(tests.clg_low(r, 'supplier_claims'), 0::numeric, 'another claim is not held by it');
  return next is((tests.clg_low(r, 'supplier_claims'), tests.clm_bal(r, 'supplier_claims'), tests.clm_broken(r)), (0::numeric, 0::numeric, null::text), 'answered today: 1156 was below zero on no day, and is empty');
end $$;

create or replace function tests.test_clg_02_a_credit_after_a_cancel()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clg02@x.test'); d date := tests.dd_today(); x uuid := tests.tr_k(r, 'x'); v uuid; w uuid; m uuid; f text; c jsonb; want jsonb;
begin
  -- A: all of it claimed, the claim cancelled today
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100)), jsonb_build_object('invoice_date', d - 20)); perform tests.clm_cancel(r, tests.clm_new(r, v, '[[1, 10]]', jsonb_build_object('claim_date', d - 15)));
  -- B: all of it received, the note reversed today
  w := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(tests.tr_k(r, 'a'), 4, 50)), jsonb_build_object('invoice_date', d - 20)); m := tests.lat_note(r, w, '[[1, 10]]', jsonb_build_object('note_date', d - 15)); perform tests.lat_rev(r, m);
  f := tests.clm_print(r); c := jsonb_build_object('kind', 'price_credit', 'amount', 300, 'return_date', d - 8);
  want := jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'before_cost_change', 'date', d, 'what', 'cost'));
  return next is(tests.clm_rerr(r, c || jsonb_build_object('invoice_id', v)) #> '{detail,errors}', want, 'a claim cancelled today: no credit before today');
  return next is(tests.clm_rerr(r, c || jsonb_build_object('invoice_id', w)) #> '{detail,errors}', jsonb_set(want, '{0,what}', '"reversal"'), 'a receipt cancelled today: neither');
  return next is(tests.clm_print(r), f, 'nothing written');
  -- the floor is the invoice's: another line of it came in and may go back, but not before the cancel
  perform tests.lat_note(r, w, '[[2, 4]]', jsonb_build_object('note_date', d - 15));
  return next is(tests.lat_errs(tests.clm_rerr(r, tests.clm_rl(w, '[[2, 1]]', jsonb_build_object('return_date', d - 1)))), 'VALIDATION_FAILED lines/stale(before_cost_change)', 'a return: the same day');
  perform tests.clm_ret(r, tests.clm_rl(w, '[[2, 1]]')); perform tests.clm_ret(r, c - 'return_date' || jsonb_build_object('invoice_id', v)); perform tests.clm_ret(r, c - 'return_date' || jsonb_build_object('invoice_id', w));
  return next is((tests.clg_low(r, 'purchases_in_transit') >= 0, tests.clm_broken(r)), (true, null::text), 'dated today: 1144 was below zero on no day');
  -- nothing was cancelled: a past day is as good as ever; an immediate purchase knows no floor
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100)), jsonb_build_object('invoice_date', d - 20));
  return next lives_ok(format('select tests.clm_ret(%L, %L)', r, c || jsonb_build_object('invoice_id', v)), 'a purchase with nothing cancelled takes a credit of a past day');
  w := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 10, 100)), jsonb_build_object('invoice_date', d - 20))) ->> 'id')::uuid; perform tests.as_postgres();
  return next lives_ok(format('select tests.clm_ret(%L, %L)', r, c || jsonb_build_object('invoice_id', w)), '... and so does an immediate one');
end $$;

create or replace function tests.test_clg_03_one_id_cancels_one_thing()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clg03@x.test'); x uuid := tests.tr_k(r, 'x'); v uuid; k1 uuid; k2 uuid; s1 uuid; s2 uuid; rq uuid := gen_random_uuid(); rs uuid := gen_random_uuid(); f text; a jsonb; no constant text := 'VALIDATION_FAILED request_id/conflict';
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100))); k1 := tests.clm_new(r, v, '[[1, 2]]'); k2 := tests.clm_new(r, v, '[[1, 1]]');
  a := tests.clm_cancel(r, k2, 'user', rq); f := tests.clm_print(r);
  return next is(tests.lat_errs(tests.clm_cerr(r, k1, 'user', 'وصلت البضاعة', rq)), no, 'the id that cancelled one claim does not cancel another');
  return next is(tests.lat_errs(tests.clm_cerr(r, k2, 'user', 'سبب آخر', rq)), no, 'the same id with another reason is not the same request');
  return next is((tests.clm_cancel(r, k2, 'user', rq) -> 'replayed', tests.clm_print(r)), ('true'::jsonb, f), 'the same request is answered again, and nothing was written');
  s1 := (tests.clm_settle(r, tests.clm_spl(k1, 'accepted', 50)) #>> '{settlement,id}')::uuid; s2 := (tests.clm_settle(r, tests.clm_spl(k1, 'rejected', 50)) #>> '{settlement,id}')::uuid;
  return next is(tests.lat_errs(tests.clm_scerr(r, s2, 'user', 'وافق المورد', rq)), no, 'nor does it cancel a settlement');
  perform tests.clm_scancel(r, s2, 'user', rs); f := tests.clm_print(r);
  return next is(tests.lat_errs(tests.clm_scerr(r, s1, 'user', 'وافق المورد', rs)), no, 'the id that cancelled one settlement does not cancel another');
  return next is(tests.lat_errs(tests.clm_scerr(r, s2, 'user', 'سبب آخر', rs)), no, 'another reason');
  return next is((tests.clm_scancel(r, s2, 'user', rs) -> 'replayed', tests.clm_print(r)), ('true'::jsonb, f), 'the same request again');
  perform tests.clm_scancel(r, s1); 
  return next is(tests.lat_errs(tests.clm_cerr(r, k1, 'user', 'وصلت البضاعة', rs)), no, 'nor a claim with the id of a settlement''s cancel');
  return next is((tests.clm_cerr(r, k2, 'mgr_u', 'وصلت البضاعة', rq) ->> 'code', tests.clm_broken(r)), ('DUPLICATE'::text, null::text), 'another user, as before; the invariants');
end $$;

create or replace function tests.test_clg_04_the_taxs_own_account()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clg04@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); o uuid; t uuid; ls jsonb; v uuid; w uuid; k uuid; p jsonb; q text := '';
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := (public.account_upsert(c, jsonb_build_object('code', '1159', 'name_ar', 'ضريبة مدخلات خاصة', 'type', 'asset', 'parent_id', (select id from public.accounts where company_id = c and code = '115'))) ->> 'id')::uuid;
  t := (public.tax_upsert(c, jsonb_build_object('name_ar', 'ض 17', 'rate', 17, 'is_inclusive', false, 'account_in', o)) ->> 'id')::uuid; perform tests.as_postgres();
  ls := jsonb_build_array(tests.pin_l(x, 10, 100, jsonb_build_object('tax_id', t)));
  v := (tests.pin_posted(r, tests.pin_pl(r, 's1', ls)) ->> 'id')::uuid; perform tests.as_postgres(); w := tests.lat_buy(r, ls); perform tests.lat_note(r, w, '[[1, 6]]');
  return next is((select trim_scale(sum(debit - credit)) from public.journal_lines where account_id = o), 340::numeric, 'two purchases: 170 and 170 on the tax''s own account');
  perform tests.clm_ret(r, tests.clm_rl(v, '[[1, 1]]')); perform tests.clm_ret(r, tests.clm_rl(w, '[[1, 1]]'));
  return next is((select trim_scale(sum(debit - credit)) from public.journal_lines where account_id = o), 306::numeric, 'a unit back of each, at once and later: 17 and 17 off it');
  perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 100, 'tax_id', t)); perform tests.clm_ret(r, jsonb_build_object('invoice_id', w, 'kind', 'price_credit', 'amount', 100, 'tax_id', t));
  return next is((select trim_scale(sum(debit - credit)) from public.journal_lines where account_id = o), 272::numeric, 'a price credit on each: 17 and 17');
  perform tests.clm_ret(r, jsonb_build_object('supplier_id', r ->> 's1', 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(jsonb_build_object('item_id', x, 'unit_id', r ->> 'piece', 'qty', 1, 'unit_cost', 100, 'tax_id', t))));
  return next is((select trim_scale(sum(debit - credit)) from public.journal_lines where account_id = o), 255::numeric, 'a return without an invoice: 17');
  k := tests.clm_new(r, w, '[[1, 4]]'); p := tests.clm_settle(r, tests.clm_spl(k, 'accepted'));
  return next is((select trim_scale(sum(debit - credit)) from public.journal_lines where account_id = o), 255 - (select tax_amount from public.purchase_claims where id = k), 'an accepted claim: its tax');
  return next is((select count(*) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = c and a.system_key = 'tax_input'), 0::bigint, 'and nothing on the default one');
end $$;

create or replace function tests.test_clg_05_the_right_without_the_cost_view()
returns setof text language plpgsql as $$
declare r jsonb := tests.his_co('clg05@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid; k uuid; s uuid; f text; q record;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100))); k := tests.clm_new(r, v, '[[1, 2]]'); s := (tests.clm_settle(r, tests.clm_spl(k, 'accepted', 50)) #>> '{settlement,id}')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false); perform tests.as_postgres(); f := tests.clm_print(r);
  perform tests.set_claims(tests.tr_k(r, 'mgr_u')); return next is((private.has_permission(c, 'purchases.return.post'), private.has_permission(c, 'inventory.cost.view')), (true, false), 'one right, and not the other');
  for q in select * from (values ('claim', tests.clm_err(r, tests.clm_pl(v, '[[1, 1]]'), 'mgr_u')), ('answer', tests.clm_serr(r, tests.clm_spl(k, 'accepted', 10), 'mgr_u')), ('cancel of a claim', tests.clm_cerr(r, k, 'mgr_u')), ('cancel of an answer', tests.clm_scerr(r, s, 'mgr_u'))) z(what, e) loop
    return next is((q.e ->> 'code', q.e #>> '{detail,permission}'), ('INSUFFICIENT_PERMISSION'::text, 'inventory.cost.view'::text), q.what || ': who may return goods and does not see costs may not');
  end loop;
  return next is(tests.clm_print(r), f, 'nothing written');
end $$;
