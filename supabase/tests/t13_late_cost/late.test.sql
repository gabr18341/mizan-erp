-- T013 PR 5c: the late cost in item profitability (the changes of value on the item card have their own group, t13_item_card).
--   ltx_01 example 2 of the spec      ltx_02 a receipt undone after a late cost; beside a claim and a price credit      ltx_03 its own day and branch; a day without a sale      ltx_04 nothing late: the answer of before, no key
--   ltx_05 the plan: ten calls of one session
create or replace function tests.test_ltx_01_example_2()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('ltx01@x.test'); a uuid := tests.tr_k(r, 'ea'); b uuid := tests.tr_k(r, 'eb'); v jsonb := tests.ico_prof(r); z jsonb; o int;
begin
  return next is((tests.ico_p(v, a), tests.ico_p(v, b), tests.ico_pt(v)), ('50 1739557.89 47557.89'::text, '10 1373600 40000'::text, '3113157.89 87557.89'::text), 'A and B: units sold, the cost, the part that came after the sale; 70,000 + 17,557.89');
  return next is((v #>> '{totals,cost}')::numeric, tests.dst_bal(r, '5111') - (r ->> 'c0')::numeric, 'the cost is the ledger''s 5111');
  z := tests.ico_card(r, a);
  return next is(tests.ico_ch(z), 'expense_distribution 30000: 33840 -> 34840 | purchase_claim 38042.11: 35529.2308 -> 36114.494', 'the card of A: two changes without a move');
  return next is((select string_agg((x ->> 'number') || ' ' || (x ->> 'invoice_id' = r ->> 'inv') || ' ' || (x ->> 'date' = tests.dd_today()::text), ', ' order by q) from jsonb_array_elements(z -> 'value_changes') with ordinality u(x, q)),
    (select string_agg(n || ' true true', ', ' order by k) from (select 1 as k, max(number) as n from private.expense_distributions where invoice_id = tests.tr_k(r, 'inv') union all select 2, number from public.purchase_claims where id = tests.tr_k(r, 'k1')) q), 'each names its document and its purchase');
  select count(*) into o from jsonb_array_elements(tests.ico_card(r, b) -> 'value_changes'); return next is(o, 1, 'B: the claim with its freight put nothing on it');
end $$;

create or replace function tests.test_ltx_02_a_receipt_undone()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ltx02@x.test'); h jsonb; x uuid; c0 numeric; f text;
begin
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["S",0,5],["E",100,"quantity"],["B",0,10,100]]'); x := (h #>> '{x,0}')::uuid;
  return next is(tests.ico_p(tests.ico_prof(r), x), '5 550 50', 'five sold, a late 100: 550, of it 50 late');
  h := tests.dsh_do(h, '["V", 0]');
  return next is((tests.ico_p(tests.ico_prof(r), x), tests.clm_bal(r, 'cogs') - (h ->> 'c0')::numeric, tests.ico_pt(tests.ico_prof(r))), ('5 500 -'::text, 500::numeric, '500 -'::text), 'the receipt undone: 500 and no late cost, as 5111');
  return next is((tests.ico_ch(tests.ico_card(r, x)), (select count(*) from public.item_value_shifts where item_id = x)), ('expense_distribution 50: 100 -> 110'::text, 2::bigint), 'the card: one change; the trace of the undone receipt is not one');
  return next ok(strpos((tests.ico_card(r, x) -> 'value_changes')::text, 'receipt_note') = 0 and strpos((tests.ico_card(r, x) -> 'rows')::text, 'receipt_note') > 0, '... the undone receipt is among the moves');
  -- twelve at 100, 120 on them, ten arrive, five sold, two claimed without the freight, a credit of 250, ten more, the receipt undone
  r := tests.dst_co('ltx02b@x.test'); h := tests.dsh_run(tests.his_new(r, '[[0, 12, 100]]', 0), '[["E",120,"quantity"],["R",1,10],["S",0,5],["C",1,2],["D",250],["B",0,10,100]]'); x := (h #>> '{x,0}')::uuid;
  return next is(tests.ico_p(tests.ico_prof(r), x), '5 560 10', 'beside a claim and a price credit: 560 with 10 late; the credit''s 125 is not in it');
  h := tests.dsh_do(h, '["V", 1]');
  return next is(tests.ico_p(tests.ico_prof(r), x), '5 550 -', '... undone: 550 and none');
  f := tests.ico_ch(tests.ico_card(r, x)); return next is((select string_agg(split_part(y, ' ', 1) || ' ' || split_part(y, ' ', 2), ', ') from unnest(string_to_array(f, ' | ')) y), 'purchase_claim 10:, purchase_return -125:', 'the card: the claim''s freight and the credit, each its own row');
end $$;

create or replace function tests.test_ltx_03_days_and_branches()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('ltx03@x.test'), 'mb', 'branch_manager', 'b'); t date := tests.dd_today(); x uuid := tests.tr_k(r, 'x'); v uuid := tests.dsr_ship(r, 6); c0 numeric; d uuid; w jsonb; y text; co uuid := tests.tr_k(r, 'company');
begin
  c0 := tests.dst_bal(r, '5111', t - 1); perform tests.lat_sell(r, 'x', 5);
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 100, t - 4), null, 'value')), jsonb_build_object('distribution_date', t - 3));
  w := tests.ico_prof(r, jsonb_build_object('from', t - 3, 'to', t - 1));
  return next is((tests.ico_p(w, x), (select z ->> 'margin' from jsonb_array_elements(w -> 'rows') z), tests.dst_bal(r, '5111', t - 1) - c0), ('0 50 50'::text, '-50.00'::text, 50::numeric), 'a span in which it was not sold holds its late cost: quantity 0, a margin below zero, as the ledger');
  return next is((tests.ico_p(tests.ico_prof(r, jsonb_build_object('from', t, 'to', t)), x), tests.ico_p(tests.ico_prof(r, jsonb_build_object('from', t - 2, 'to', t)), x)), ('5 500 -'::text, '5 500 -'::text), 'the day of the sale: 500 and none');
  perform tests.dst_cancel(r, d);
  return next is((tests.ico_p(tests.ico_prof(r, jsonb_build_object('from', t, 'to', t)), x), tests.ico_p(tests.ico_prof(r), x)), ('5 450 -50'::text, '5 500 -'::text), 'cancelled today: it comes off today, and the whole span has none');
  perform tests.frt_exp(r, v, 100);
  return next is((tests.ico_p(tests.ico_prof(r, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'main'))), x), tests.ico_prof(r, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b'))) -> 'rows'), ('5 550 50'::text, '[]'::jsonb), 'the branch of the purchase');
  perform tests.as_user(tests.tr_k(r, 'mb')); y := tests.inv_err(format('select public.report_item_profitability(%L, %L::jsonb)', co, jsonb_build_object('from', t - 9, 'to', t))) ->> 'code'; perform tests.as_postgres();
  return next is((y, case when y is null then tests.ico_prof(r, '{}', 'mb') -> 'rows' end), (null::text, '[]'::jsonb), 'the manager of B sees nothing of it');
end $$;

create or replace function tests.test_ltx_04_nothing_late()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ltx04@x.test'); x uuid := tests.tr_k(r, 'x'); v jsonb; c jsonb; i uuid;
begin
  i := tests.dsr_ship(r, 2); perform tests.lat_sell(r, 'x', 10); v := tests.ico_prof(r); c := tests.ico_card(r, x);
  return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(v #> '{rows,0}') k), 'code,cost,key,label,margin,margin_pct,qty,sales', 'a row has the keys of before');
  return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(v -> 'totals') k), 'cost,margin,margin_pct,sales', '... and the totals');
  return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(c) k), 'cost_visible,from,item,next,now,opening,rows,to,totals,truncated', '... and the card');
  -- all of it sold, then a late cost: nothing on the card changed, the cost is in profitability
  perform tests.frt_exp(r, i, 100);
  return next is((tests.ico_p(tests.ico_prof(r), x), tests.ico_card(r, x) ? 'value_changes'), ('10 1100 100'::text, false), 'all sold: 100 late, and no change of value on the card');
end $$;

create or replace function tests.test_ltx_05_the_plan()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('ltx05@x.test'); i int; a text; n int := 0;
begin
  return next is((select array_to_string(proconfig, ' ') from pg_proc where oid = 'public.report_item_profitability(uuid,jsonb)'::regprocedure), 'search_path="" statement_timeout=15s plan_cache_mode=force_custom_plan', 'a plan for the values of each call');
  return next is((select count(*)::int from pg_proc where proname in ('report_item_card', 'report_import_costs', 'report_import_expenses') and proconfig::text ~ 'plan_cache_mode'), 0, '... on this function alone');
  a := tests.ico_prof(r)::text; for i in 1 .. 9 loop n := n + (tests.ico_prof(r)::text = a)::int; end loop;
  return next is((n, current_setting('plan_cache_mode')), (9, 'auto'::text), 'ten calls, one answer, to the letter and in its order; the session keeps its own setting');
end $$;
