-- T013 PR 5c: goods sent back to a supplier between a cost and its undo. Their freight goes to 5111 with the return and is not in item profitability (the accountant's answer, as before this PR), so what the
-- undo gives back of it is not there either: «the returned units first» (file 3, decision A). Each row: the ledger's 5111, what the report says without the late cost (its body before), and what it says now.
--   ltr_01 the four rows of the review, and other stock beside both kinds      ltr_02 claims, receipts, our truck, customers, goods written off, two sources      ltr_03 dollars, several lines      ltr_04 one amount in the row and the totals      ltr_05 one item on two lines of different freight, received on two sides of the distribution      ltr_06 a known limit, as it stands
-- the operations of his_do and dsh_do; ["CF", line, quantity] a claim with its freight, ["A", k, outcome] the supplier's whole answer to claim k, ["Z", k] taken back; ["PB", k, quantity]: back to the other supplier, of the purchase that document k made; ["ED", k]: the distribution k edited to the same amount
create or replace function tests.ltr_do(h jsonb, op jsonb) returns jsonb language plpgsql as $$
declare r jsonb := h -> 'r'; a text := op ->> 0; i uuid; v uuid;
begin
  if a not in ('PB', 'ED', 'CF', 'A', 'Z') then return tests.dsh_do(h, op); end if;
  if a <> 'CF' then i := (h -> 'docs' -> (op ->> 1)::int ->> 'id')::uuid; end if;
  if a = 'CF' then v := tests.clm_new(r, (h ->> 'inv')::uuid, jsonb_build_array(jsonb_build_array(op -> 1, op -> 2)), tests.frt_with());
  elsif a = 'A' then v := (tests.clm_settle(r, tests.clm_spl(i, op ->> 2)) #>> '{settlement,id}')::uuid;
  elsif a = 'Z' then perform tests.clm_scancel(r, i);
  elsif a = 'PB' then
    v := (tests.clm_ret(r, jsonb_build_object('invoice_id', i, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', tests.rcp_line(i, 1), 'qty', op -> 2)))) ->> 'id')::uuid;
  else
    v := tests.dst_new(r, (h ->> 'inv')::uuid, (select jsonb_agg(jsonb_build_array(s.journal_line_id, null, 'quantity')) from private.expense_distribution_sources s where s.distribution_id = i),
           jsonb_build_object('replaces', jsonb_build_object('distribution_id', i, 'reason', 'تعديل')));
  end if;
  return jsonb_set(h, '{docs}', (h -> 'docs') || jsonb_build_array(jsonb_build_object('k', case a when 'ED' then 'E' when 'CF' then 'C' else a end, 'id', v, 'q', op -> 2, 'i', op -> 1)));
end $$;
-- «5111 | without the late cost | cost, late» after the operations; the late amount on the row is what the cost column got
create or replace function tests.ltr_go(r jsonb, p_ops jsonb, p_lines jsonb default '[[0, 10, 100]]', p_rate numeric default null) returns text language plpgsql as $$
declare h jsonb; o jsonb; x jsonb;
begin
  h := tests.his_new(r, p_lines, 0);
  if p_rate is not null then h := h || jsonb_build_object('inv', tests.frt_buy(r, (select jsonb_agg(tests.pin_l((h #>> '{x,0}')::uuid, (l ->> 1)::numeric, (l ->> 2)::numeric) order by n) from jsonb_array_elements(p_lines) with ordinality q(l, n)), p_rate)); end if;
  for o in select e from jsonb_array_elements(p_ops) e loop h := tests.ltr_do(h, o); end loop;
  select e into x from jsonb_array_elements(tests.ico_prof(r) -> 'rows') e where e ->> 'key' = h #>> '{x,0}';
  return concat_ws(' | ', trim_scale(tests.clm_bal(r, 'cogs') - (h ->> 'c0')::numeric), coalesce(trim_scale((x ->> 'cost')::numeric - coalesce((x ->> 'late_cost')::numeric, 0))::text, 'no row'),
                   coalesce(trim_scale((x ->> 'cost')::numeric) || ', ' || coalesce(trim_scale((x ->> 'late_cost')::numeric)::text, '-'), 'no row'));
end $$;
-- [[name, operations, what ltr_go says], ...], each on an item of its own
create or replace function tests.ltr_all(p_email text, p_cases jsonb) returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co(p_email); c jsonb;
begin
  for c in select e from jsonb_array_elements(p_cases) e loop return next is(tests.ltr_go(r, c -> 1), c ->> 2, c ->> 0); end loop;
end $$;

create or replace function tests.test_ltr_01_the_rows()
returns setof text language plpgsql as $$
begin
  return query select * from tests.ltr_all('ltr01@x.test', '[
    ["2 sold, 100 distributed, 4 sent back: their 40 are on 5111 and not in the report", [["R",1,10],["S",0,2],["E",100,"quantity"],["P",1,4]], "260 | 200 | 220, 20"],
    ["1: then cancelled: the 20 of the sold come off, the 40 of the returned were never in", [["R",1,10],["S",0,2],["E",100,"quantity"],["P",1,4],["X",2]], "200 | 200 | 200, -"],
    ["2: or edited to the same amount: 2 of the 6 that were kept", [["R",1,10],["S",0,2],["E",100,"quantity"],["P",1,4],["ED",2]], "233.33 | 200 | 233.33, 33.33"],
    ["3: nothing sold: no row", [["R",1,10],["E",100,"quantity"],["P",1,5],["X",1]], "0 | no row | no row"],
    ["4: ten of another purchase sent back, then the cancel: no row", [["R",1,10],["E",100,"quantity"],["B",0,10,100],["PB",2,10],["X",1]], "-50 | no row | no row"],
    ["sold after the distribution: the 20 that the sale carried come off", [["R",1,10],["E",100,"quantity"],["S",0,2],["P",1,4],["X",1]], "200 | 220 | 200, -20"],
    ["other stock and both kinds: the returned units first", [["B",0,10,100],["R",1,10],["E",100,"quantity"],["PB",0,10],["S",0,5],["X",2]], "525 | 525 | 525, -"],
    ["... and the same when the sale came before the return", [["B",0,10,100],["R",1,10],["E",100,"quantity"],["S",0,5],["PB",0,10],["X",2]], "525 | 525 | 525, -"],
    ["... and without a return, as the ledger", [["B",0,10,100],["R",1,10],["E",100,"quantity"],["S",0,15],["X",2]], "1525 | 1575 | 1525, -50"]]');
end $$;

create or replace function tests.test_ltr_02_beside_other_documents()
returns setof text language plpgsql as $$
begin
  return query select * from tests.ltr_all('ltr02@x.test', '[
    ["a claim cancelled, three of another purchase sent back meanwhile", [["B",0,10,100],["R",1,8],["E",100,"quantity"],["S",0,2],["C",1,2],["PB",0,3],["X",4]], "225.97 | 208.89 | 208.89, -"],
    ["... nothing sold: no row", [["B",0,10,100],["R",1,8],["E",100,"quantity"],["C",1,2],["PB",0,10],["X",3]], "55.56 | no row | no row"],
    ["... accepted, the answer taken back, cancelled", [["B",0,10,100],["R",1,8],["E",100,"quantity"],["S",0,2],["C",1,2],["A",4,"accepted"],["PB",0,3],["Z",5],["X",4]], "225.97 | 208.89 | 208.89, -"],
    ["... refused, the answer taken back, cancelled", [["B",0,10,100],["R",1,8],["E",100,"quantity"],["S",0,2],["C",1,2],["A",4,"rejected"],["PB",0,3],["Z",5],["X",4]], "225.97 | 208.89 | 208.89, -"],
    ["... its own goods were sold before it: what it had put there comes off whole", [["R",1,8],["S",0,6],["E",100,"quantity"],["C",1,2],["B",0,10,100],["PB",4,10],["X",3]], "675.83 | 600 | 660, 60"],
    ["a claim that stands, goods sent back after it: the sold units'' part alone", [["R",1,8],["E",100,"quantity"],["S",0,2],["C",1,2],["A",3,"rejected"],["P",1,3]], "262.5 | 220 | 225, 5"],
    ["a receipt undone between the two", [["R",1,4],["R",1,6],["S",0,2],["E",100,"quantity"],["P",1,3],["V",0],["X",3]], "200 | 200 | 200, -"],
    ["... one whose goods had been sold: its part had gone back with it", [["R",1,4],["R",1,6],["S",0,5],["E",100,"quantity"],["B",0,10,100],["V",0],["P",1,3],["X",3]], "478.18 | 500 | 500, -"],
    ["a receipt after the distribution", [["R",1,4],["E",100,"quantity"],["S",0,2],["R",1,6],["P",1,3],["X",1]], "200 | 220 | 200, -20"],
    ["all of it received after", [["E",100,"quantity"],["R",1,10],["S",0,2],["P",1,3],["X",0]], "200 | 220 | 200, -20"],
    ["our own truck went and arrived", [["R",1,10],["E",100,"quantity"],["T",0,3],["S",0,2],["P",1,2],["I",2],["X",1]], "200 | 220 | 200, -20"],
    ["a customer brought one of four back", [["R",1,10],["E",100,"quantity"],["S",0,4],["G",2,1],["P",1,3],["X",1]], "300 | 330 | 300, -30"],
    ["... all four, sold before the distribution", [["R",1,10],["S",0,4],["E",100,"quantity"],["G",1,4],["P",1,5],["X",2]], "-20 | 0 | 0, -"],
    ["sold and not delivered", [["R",1,10],["E",100,"quantity"],["U",0,2],["P",1,3],["X",1]], "200 | 220 | 200, -20"],
    ["two written off: what the cancel gives back of them is on 5111, and here", [["R",1,10],["E",100,"quantity"],["W",0,2],["P",1,3],["X",1]], "-20 | 0 | -20, -20"],
    ["two distributions, the older cancelled first", [["R",1,10],["E",100,"quantity"],["E",200,"quantity"],["S",0,2],["P",1,3],["X",1],["X",2]], "200 | 260 | 200, -60"],
    ["... the newer first", [["R",1,10],["E",100,"quantity"],["E",200,"quantity"],["S",0,2],["P",1,3],["X",2],["X",1]], "200 | 260 | 200, -60"],
    ["... sent back before and after the second, the first cancelled", [["R",1,10],["E",100,"quantity"],["P",1,2],["E",200,"quantity"],["S",0,2],["P",1,3],["X",1]], "325 | 270 | 250, -20"],
    ["of another purchase, and sold", [["R",1,10],["B",0,10,100],["E",100,"quantity"],["S",0,4],["PB",1,6],["X",2]], "450 | 420 | 420, -"],
    ["a receipt undone is no return to the supplier: one sent back, two sold", [["R",1,4],["R",1,6],["E",100,"quantity"],["S",0,2],["P",1,1],["V",0],["X",2]], "200 | 220 | 200, -20"]]');
end $$;

create or replace function tests.test_ltr_03_dollars()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ltr03@x.test'); l jsonb := '[[0, 3, 33.33], [0, 7, 12.49]]';
begin
  return next is(tests.ltr_go(r, '[["R",1,3,2,7],["E",33333.33,"value"],["S",0,1],["P",1,1],["P",2,3],["X",1]]', l, 2500.55), '57287.6 | 50198.64 | 46865.31, -3333.33', 'a unit sold, one dear and three cheap sent back, cancelled');
  return next is(tests.ltr_go(r, '[["R",1,3,2,7],["E",33333.33,"value"],["P",1,1],["P",2,3],["X",1]]', l, 2500.55), '10422.29 | no row | no row', 'nothing sold: no cent is left');
  return next is(tests.ltr_go(r, '[["R",1,3,2,7],["E",33333.33,"value"],["P",1,3],["X",1]]', l, 2500.55), '-109434.07 | no row | no row', '... the dear line sent back whole');
  return next is(tests.ltr_go(r, '[["R",1,3],["E",33333.33,"value"],["R",2,7],["P",2,5],["X",1]]', l, 2500.55), '72607.49 | no row | no row', '... the cheap line received after the distribution');
  return next is(tests.ltr_go(r, '[["R",1,3],["E",33333.33,"value"],["R",2,7],["S",0,1],["P",2,5],["X",1]]', l, 2500.55), '120584.74 | 50198.64 | 46124.01, -4074.63', '... and one sold as well, an approximation (46865.31 without the distribution): the lines carry different amounts a unit and came on different days');
  return next is(tests.ltr_go(r, '[["B",0,10,25000],["R",1,8],["E",100000,"quantity"],["S",0,2],["CF",1,2],["PB",0,3],["X",4]]', '[[0, 10, 10]]', 2500.00), '72222.22 | 58888.89 | 58888.89, -', 'a claim with its freight cancelled, goods bought elsewhere sent back meanwhile');
  return next is(tests.ltr_go(r, '[["R",1,3],["S",0,1],["E",33333.33,"value"],["R",2,7],["S",0,1],["P",2,1],["X",2]]', '[[0, 3, 12.49], [0, 7, 33.33]]', 2500.55), '95405.21 | 106527.74 | 106527.74, -', 'sold before and after, the dear line received later: what is left out is no more than the cancel took beyond its own');
end $$;

create or replace function tests.test_ltr_04_its_own_day_and_the_totals()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ltr04@x.test'); h jsonb := tests.his_new(r, '[[0, 10, 100]]', 0); o jsonb; x uuid := (h #>> '{x,0}')::uuid; t date := tests.dd_today(); v jsonb;
begin
  for o in select e from jsonb_array_elements('[["R",1,10],["E",100,"quantity"],["S",0,2],["P",1,4],["X",1]]') e loop h := tests.ltr_do(h, o); end loop;
  v := tests.ico_prof(r);
  return next is((tests.ico_p(v, x), tests.ico_pt(v)), ('2 200 -20'::text, '200 -20'::text), 'the row and the totals: one amount');
  return next is(tests.ico_prof(r, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b'))) -> 'rows', '[]'::jsonb, 'nothing of it in another branch');
  return next is(tests.ico_prof(r, jsonb_build_object('from', t - 9, 'to', t - 1)) -> 'rows', '[]'::jsonb, '... or in the days before');
end $$;

-- never below zero, and nearer to the cost without any distribution (505, 125, 100, 300) than the average alone would bring it; not exact: the undo takes the units in the order they came
create or replace function tests.test_ltr_05_two_lines_two_sides()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('ltr05@x.test'); c jsonb; a text;
begin
  for c in select e from jsonb_array_elements('[[[[0,10,1000],[0,10,10]], 5000, 1, "2259.55 | 755 | 259.95, -495.05"], [[[0,10,150],[0,10,100]], 1250, 1, "212.5 | 187.5 | 112.5, -75"], [[[0,10,120],[0,10,80]], 400, 1, "224 | 120 | 96, -24"], [[[0,10,120],[0,10,80]], 400, 3, "424 | 360 | 290.18, -69.82"]]') e loop
    a := tests.ltr_go(r, jsonb_build_array('["R",1,10]'::jsonb, jsonb_build_array('E', c -> 1, 'value'), '["R",2,10]'::jsonb, jsonb_build_array('S', 0, c -> 2), '["P",2,8]'::jsonb, '["X",1]'::jsonb), c -> 0);
    return next is(a, c ->> 3, format('%s on lines at %s and %s, %s sold', c -> 1, c #> '{0,0,2}', c #> '{0,1,2}', c -> 2));
    return next ok(split_part(split_part(a, ' | ', 3), ',', 1)::numeric > 0, '... and not below zero');
  end loop;
end $$;
-- cancelled, then a customer brings the goods back at the cost of their sale, freight in it, and they go to the supplier: the entry of that return is not read, so what the cancel took off stays off
create or replace function tests.test_ltr_06_back_from_a_customer_after_the_cancel()
returns setof text language plpgsql as $$
begin
  return query select * from tests.ltr_all('ltr06@x.test', '[
    ["a known limit: -50 on an item of quantity 0, where the cost is 0", [["R",1,10],["E",100,"quantity"],["S",0,5],["X",1],["G",2,5],["P",1,10]], "0 | 0 | -50, -50"],
    ["... the same expense entered again: 0", [["R",1,10],["E",100,"quantity"],["S",0,5],["X",1],["E",100,"quantity"],["G",2,5],["P",1,10]], "100 | 0 | 0, -"]]');
end $$;
