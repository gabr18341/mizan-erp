-- T013 PR 5b: the item card's changes of cost without a move.
--   icd_01 example 2 of the spec: each names its document      icd_02 a receipt undone after a late cost: its trace is no change; beside a claim and a price credit
--   icd_03 nothing changed: the answer of before, no key       icd_04 the undo of each, pages, the last 200, who sees what
create or replace function tests.test_icd_01_example_2()
returns setof text language plpgsql as $$
declare r jsonb := tests.frt_ex1('icd01@x.test'); a uuid := tests.tr_k(r, 'ea'); b uuid := tests.tr_k(r, 'eb'); z jsonb; o int;
begin
  z := tests.ico_card(r, a);
  return next is(tests.ico_ch(z), 'expense_distribution 30000: 33840 -> 34840 | purchase_claim 38042.11: 35529.2308 -> 36114.494', 'the card of A: two changes without a move');
  return next is((select string_agg((x ->> 'number') || ' ' || (x ->> 'invoice_id' = r ->> 'inv') || ' ' || (x ->> 'date' = tests.dd_today()::text), ', ' order by q) from jsonb_array_elements(z -> 'value_changes') with ordinality u(x, q)),
    (select string_agg(n || ' true true', ', ' order by k) from (select 1 as k, max(number) as n from private.expense_distributions where invoice_id = tests.tr_k(r, 'inv') union all select 2, number from public.purchase_claims where id = tests.tr_k(r, 'k1')) q), 'each names its document and its purchase');
  select count(*) into o from jsonb_array_elements(tests.ico_card(r, b) -> 'value_changes'); return next is(o, 1, 'B: the claim with its freight put nothing on it');
end $$;

create or replace function tests.test_icd_02_a_receipt_undone()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('icd02@x.test'); h jsonb; x uuid; f text;
begin
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["S",0,5],["E",100,"quantity"],["B",0,10,100],["V",0]]'); x := (h #>> '{x,0}')::uuid;
  return next is((tests.ico_ch(tests.ico_card(r, x)), (select count(*) from public.item_value_shifts where item_id = x)), ('expense_distribution 50: 100 -> 110'::text, 2::bigint), 'the card: one change; the trace of the undone receipt is not one');
  return next ok(strpos((tests.ico_card(r, x) -> 'value_changes')::text, 'receipt_note') = 0 and strpos((tests.ico_card(r, x) -> 'rows')::text, 'receipt_note') > 0, '... the undone receipt is among the moves');
  -- twelve at 100, 120 on them, ten arrive, five sold, two claimed without the freight, a credit of 250, ten more, the receipt undone
  r := tests.dst_co('icd02b@x.test'); h := tests.dsh_run(tests.his_new(r, '[[0, 12, 100]]', 0), '[["E",120,"quantity"],["R",1,10],["S",0,5],["C",1,2],["D",250],["B",0,10,100],["V",1]]'); x := (h #>> '{x,0}')::uuid;
  f := tests.ico_ch(tests.ico_card(r, x)); return next is((select string_agg(split_part(y, ' ', 1) || ' ' || split_part(y, ' ', 2), ', ') from unnest(string_to_array(f, ' | ')) y), 'purchase_claim 10:, purchase_return -125:', 'the card: the claim''s freight and the credit, each its own row');
end $$;

create or replace function tests.test_icd_03_nothing_changed()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('icd03@x.test'); x uuid := tests.tr_k(r, 'x'); c jsonb; i uuid;
begin
  i := tests.dsr_ship(r, 2); perform tests.lat_sell(r, 'x', 10); c := tests.ico_card(r, x);
  return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(c) k), 'cost_visible,from,item,next,now,opening,rows,to,totals,truncated', 'the keys of before');
  perform tests.frt_exp(r, i, 100);
  return next is(tests.ico_card(r, x) ? 'value_changes', false, 'all sold, then a cost distributed: no change of value on the card');
end $$;

create or replace function tests.test_icd_04_who_and_how_many()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.dst_co('icd04@x.test'), 'acc', 'accountant'), 'mb', 'branch_manager', 'b'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 12, 100))); d uuid; k uuid; z jsonb; w jsonb; num text;
begin
  perform tests.lat_note(r, v, '[[1, 4]]'); perform tests.lat_note(r, v, '[[1, 6]]'); d := tests.frt_exp(r, v, 120); perform tests.dst_cancel(r, d); perform tests.frt_exp(r, v, 120); k := tests.clm_new(r, v, '[[1, 2]]'); perform tests.clm_cancel(r, k); perform tests.clm_ret(r, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 12));
  z := tests.ico_card(r, x);
  return next is(tests.ico_ch(z), 'expense_distribution 100: 100 -> 110 | expense_distribution undone -100: 110 -> 100 | expense_distribution 100: 100 -> 110 | purchase_claim 20: 110 -> 112 | purchase_claim undone -20: 112 -> 110 | purchase_return -10: 110 -> 109', 'each document and its undo, in their order');
  return next is((select string_agg(distinct coalesce(y ->> 'number', '-') ~ '^(EXD|CLM|PRT)-' || ' ' || (y ->> 'invoice_id' = v::text), ',') from jsonb_array_elements(z -> 'value_changes') y), 'true true', 'every one has its number');
  return next is((tests.ico_card(r, x, '{"limit": 1}') ? 'value_changes', tests.ico_card(r, x, jsonb_build_object('limit', 1, 'after', tests.ico_card(r, x, '{"limit": 1}') -> 'next')) ? 'value_changes', tests.ico_card(r, x, '{"limit": 1}') -> 'truncated'), (true, false, 'true'::jsonb), 'on the first page alone');
  return next is((tests.ico_ch(tests.ico_card(r, x, jsonb_build_object('warehouse_id', r ->> 'w'))), tests.ico_card(r, x, jsonb_build_object('from', tests.dd_today() - 9, 'to', tests.dd_today() - 1)) ? 'value_changes'), (tests.ico_ch(z), false), 'one warehouse: the cost is one for all; a span before them: none');
  -- who
  return next is((tests.ico_card(r, x, '{}', 'km_u') ? 'value_changes', strpos(tests.ico_card(r, x, '{}', 'km_u')::text, 'avg_')), (false, 0), 'the storekeeper: no key');
  return next is(tests.ico_card(r, x, '{}', 'mb') ? 'value_changes', false, 'the manager of B: not of a branch he cannot reach');
  delete from public.role_permissions where role_code = 'accountant' and permission like 'purchases.%'; w := tests.ico_card(r, x, '{}', 'acc');
  return next is((select string_agg(distinct q, ',') from jsonb_array_elements(w -> 'value_changes') y cross join lateral (select string_agg(j, ' ' order by j) as q from jsonb_object_keys(y) j) q), 'amount avg_after avg_before date source_type undo', 'who sees costs and reads no purchases: no number and no id');
  -- 210 changes: the last 200
  insert into public.item_value_shifts (company_id, branch_id, item_id, source_type, source_id, received_amount, inventory_amount, cogs_amount, received_qty, kept_qty, pool_qty, own_transit_qty, avg_before, avg_after, shift_date, created_at)
  select c, tests.tr_k(r, 'main'), x, 'expense_distribution', gen_random_uuid(), g, g, 0, 10, 10, 10, 0, 1, 2, tests.dd_today(), clock_timestamp() + g * interval '1 second' from generate_series(1, 210) g;
  z := tests.ico_card(r, x) -> 'value_changes';
  return next is((jsonb_array_length(z), (z #>> '{0,amount}')::numeric, (z #>> '{199,amount}')::numeric), (200, 11::numeric, 210::numeric), 'the last two hundred, the oldest of them first');
end $$;
