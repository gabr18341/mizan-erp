-- T013 PR 4a, fix round 1 (H1): an undo that takes anything off stock while any of the goods are in our own truck is refused: it would take the truck's part from what is in hand, or from the cost of
-- sales with nothing sold.   dsh_08 a distribution: its cancel and its edit      dsh_09 a claim      dsh_10 random histories with the truck on the road
-- p_ops, then the undo of the document p_k with the truck on the road, and once it arrived
create or replace function tests.dsh_truck(r jsonb, p_line jsonb, p_car numeric, p_ops jsonb, p_sent int, p_k int, p_fig text, p_1144 numeric)
returns setof text language plpgsql as $$
declare h jsonb; f text; e jsonb; was text; d uuid; n text := p_sent || ' of 10 sent'; want jsonb; w int := jsonb_array_length(p_ops);
begin
  h := tests.dsh_run(tests.his_new(r, p_line, p_car), p_ops || jsonb_build_array(jsonb_build_array('T', 0, p_sent))); d := (h -> 'docs' -> p_k ->> 'id')::uuid; was := tests.his_fig(h); f := tests.dst_print(r);
  want := jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'own_transit', 'item_id', h -> 'x' -> 0));
  e := case when p_ops -> p_k ->> 0 = 'E' then tests.dst_cerr(r, d) else tests.clm_cerr(r, d) end;
  return next is(e, want, n || ': refused, the goods are on the road');
  if p_ops -> p_k ->> 0 = 'E' then
    e := tests.dst_err(r, tests.dst_pl((h ->> 'inv')::uuid, jsonb_build_array(jsonb_build_array((select journal_line_id from private.expense_distribution_sources where distribution_id = d), null, 'value')), jsonb_build_object('replaces', jsonb_build_object('distribution_id', d, 'reason', 'x'))));
    return next is(e, want, '... its edit too');
  end if;
  return next is((tests.dst_print(r), tests.his_fig(h)), (f, was), '... nothing written');
  h := tests.dsh_run(h, jsonb_build_array(jsonb_build_array('I', w), jsonb_build_array('X', p_k)));
  return next is((tests.his_fig(h), tests.his_1144(h), tests.dst_broken(r)), (p_fig, p_1144, null::text), '... and the truck unloaded: as if it had never been');
end $$;
create or replace function tests.test_dsh_08_truck_distribution()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsh08@x.test'); q record; h jsonb; d uuid;
begin
  for q in select * from (values (9), (6), (5), (10), (1)) z(n) loop
    return query select * from tests.dsh_truck(r, '[[0, 10, 100]]', 0, '[["R",1,10],["E",1000,"quantity"]]', q.n, 1, '1000 / 0', 0);
  end loop;
  return query select * from tests.dsh_truck(r, '[[0, 10, 100]]', 0, '[["R",1,10],["E",300,"quantity"]]', 8, 1, '1000 / 0', 0);
  -- an edit, once the truck is unloaded
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["E",1000,"quantity"],["T",0,9],["I",2]]'); d := (h #>> '{docs,1,id}')::uuid;
  perform tests.dst_new(r, (h ->> 'inv')::uuid, jsonb_build_array(jsonb_build_array((select journal_line_id from private.expense_distribution_sources where distribution_id = d), 500, 'quantity')), jsonb_build_object('replaces', jsonb_build_object('distribution_id', d, 'reason', 'x')));
  return next is((tests.his_fig(h), tests.dst_broken(r)), ('1500 / 0'::text, null::text), 'the truck unloaded, its edit goes: 1,500 and no cost of sales');
  -- it takes nothing off stock: the truck's other goods are no hindrance
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["E",1000,"quantity"],["B",0,5,100],["T",0,3],["X",0]]');
  return next is((tests.his_fig(h), tests.his_1144(h), tests.dst_broken(r)), ('500 / 0'::text, 1000::numeric, null::text), 'nothing of it arrived yet, others on the road: it goes');
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["E",1000,"quantity"],["S",0,10],["B",0,5,100],["T",0,3],["X",1]]');
  return next is((tests.his_fig(h), tests.dst_broken(r)), ('500 / 1000'::text, null::text), 'all of it sold, others on the road: it goes');
  -- nothing in the truck: the floor stays as it was
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100]]', 0), '[["R",1,10],["E",1000,"quantity"],["S",0,9],["X",1]]');
  return next is(tests.his_fig(h), '100 / 900', 'nine sold, none on the road: theirs from the cost of sales');
end $$;
create or replace function tests.test_dsh_09_truck_claim()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsh09@x.test'); q record; h jsonb;
begin
  -- 20 at 1 with a carriage of 2,000: 10 arrive, 10 are claimed and their 1,000 of carriage goes onto the ten that are here
  for q in select * from (values (9), (6), (5), (10), (1)) z(n) loop
    return query select * from tests.dsh_truck(r, '[[0, 20, 1]]', 2000, '[["R",1,10],["C",1,10]]', q.n, 1, '1010 / 0', 1010);
  end loop;
  -- the truck sent before the claim, and a sale after it (pin 28 of t13_value)
  h := tests.dsh_run(tests.his_new(r, '[[0, 12, 100]]', 120), '[["R",1,10],["T",0,4],["C",1,2],["S",0,3]]');
  return next is(tests.clm_cerr(r, (h #>> '{docs,2,id}')::uuid) #>> '{detail,reason}', 'own_transit', 'the truck sent before the claim: refused too');
end $$;
create or replace function tests.test_dsh_10_truck_random()
returns setof text language plpgsql as $$
declare v jsonb := tests.dsh_random('dsh10@x.test', 0.43, 60, true);
begin
  return next is(v -> 'bad', '[]'::jsonb, format('60 histories with our truck on the road, %s documents: %s undos as if the document had never been, %s refused, %s not compared', v ->> 'steps', v ->> 'compared', v ->> 'held', v ->> 'left'));
  return next ok((v ->> 'truck')::int >= 15 and (v ->> 'held')::int >= 5, format('%s of them with our truck in the history, %s refused while it was on the road', v ->> 'truck', v ->> 'held'));
end $$;
