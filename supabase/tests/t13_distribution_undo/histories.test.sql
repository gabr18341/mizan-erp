-- T013 PR 4a: the undo of a distribution by histories: pinned ones (the brief, §6), and random ones beside claims (the generator of t13_value, with distributions).
--   dsh_01 the accepted differences b, c, d      dsh_02 exact ones      dsh_03 returned units; nothing kept; two distributions      (dsh_04 .. dsh_07: random.test.sql)
create or replace function tests.dsh_pin(r jsonb, p_name text, p_line text, p_ops jsonb, p_fig text, p_never text, p_1144 numeric default 0, p_5114 text default null)
returns setof text language plpgsql as $$
declare h jsonb; g jsonb; c0 numeric := tests.clm_bal(r, 'inventory_adjust'); c1 numeric;
begin
  h := tests.dsh_run(tests.his_new(r, p_line::jsonb, 0), p_ops);
  return next is((tests.his_fig(h), tests.his_1144(h)), (p_fig, p_1144), p_name || ': ' || p_ops::text);
  c1 := tests.clm_bal(r, 'inventory_adjust') - c0;
  return next is((tests.dst_broken(r), tests.dst_bal(r, '5121') >= 0), (null::text, true), '... the invariants');
  if p_never is not null then
    g := tests.his_new(r, p_line::jsonb, 0);
    -- without any distribution
    g := tests.dsh_run(g, (select jsonb_agg(case when e ->> 0 = 'E' or (e ->> 0 = 'X' and p_ops -> (e ->> 1)::int ->> 0 = 'E') then '["-"]'::jsonb else e end order by n) from jsonb_array_elements(p_ops) with ordinality q(e, n)));
    return next is((tests.his_fig(g), tests.his_1144(g)), (p_never, p_1144), '... and without it');
  end if;
  if p_5114 is not null then return next is(trim_scale(c1) || ' ' || trim_scale(tests.clm_bal(r, 'inventory_adjust') - c0 - c1), p_5114, '... 5114, with and without'); end if;
end $$;
create or replace function tests.test_dsh_01_accepted_differences()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsh01@x.test'); l text := '[[0, 10, 100]]'; l0 numeric;
begin
  return query select * from tests.dsh_pin(r, '1, exception c', l, '[["R",1,10],["E",100,"quantity"],["Q",0,-2],["X",1]]', '800 / -20', '800 / 0', 0, '220 200');
  return query select * from tests.dsh_pin(r, '2, exception c', l, '[["R",1,10],["E",100,"quantity"],["Q",0,2],["X",1]]', '1220 / 0', '1200 / 0', 0, '-220 -200');
  l0 := tests.clm_bal(r, 'inventory_loss');
  return query select * from tests.dsh_pin(r, '3, exception b', l, '[["R",1,10],["E",100,"quantity"],["W",0,3],["X",1]]', '700 / -30', '700 / 0');
  return next is(tests.clm_bal(r, 'inventory_loss') - l0, 630::numeric, '... 5113: 330 with it, 300 without');
  return query select * from tests.dsh_pin(r, '4, exception d', l, '[["R",1,10],["E",100,"quantity"],["S",0,10],["B",0,10,100],["S",0,5],["G",2,3],["X",1]]', '830 / 1170', '800 / 1200');
  return query select * from tests.dsh_pin(r, '5, exception d', l, '[["R",1,10],["E",100,"quantity"],["S",0,5],["X",1],["G",2,2]]', '720 / 280', '700 / 300');
end $$;
create or replace function tests.test_dsh_02_exact()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsh02@x.test'); q record;
begin
  for q in select * from (values ('[["E",120,"quantity"],["R",1,10],["S",0,5],["X",0]]', '500 / 500', 200), ('[["R",1,10],["S",0,5],["E",120,"quantity"],["X",2]]', '500 / 500', 200),
      ('[["R",1,10],["S",0,5],["E",120,"quantity"],["B",0,10,100],["X",2]]', '1500 / 500', 200), ('[["R",1,10],["E",120,"quantity"],["V",0],["X",1]]', '0 / 0', 1200),
      ('[["R",1,10],["S",0,5],["E",120,"quantity"],["B",0,10,100],["V",0],["X",2]]', '500 / 500', 1200), ('[["R",1,10],["E",120,"quantity"],["P",1,2],["X",1]]', '800 / 0', 200),
      ('[["E",120,"quantity"],["R",1,6],["E",60,"quantity"],["S",0,3],["X",0],["R",1,6],["X",2]]', '900 / 300', 0), ('[["R",1,10],["T",0,4],["E",120,"quantity"],["I",1],["X",2]]', '1000 / 0', 200)) z(ops, fig, t) loop
    return query select * from tests.dsh_pin(r, 'exact', '[[0, 12, 100]]', q.ops::jsonb, q.fig, q.fig, q.t);
  end loop;
end $$;
create or replace function tests.test_dsh_03_units()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsh03@x.test'); h jsonb; d uuid; v uuid; x uuid := tests.tr_k(r, 'x');
begin
  h := tests.dsh_run(tests.his_new(r, '[[0, 10, 100], [1, 10, 100]]', 0, null, 2), '[["R",1,10,2,10],["P",1,5],["E",150,"quantity"]]');
  return next is((select string_agg(trim_scale(k.stock_value_base)::text, ' ' order by e.n) from jsonb_array_elements_text(h -> 'x') with ordinality e(i, n) join public.item_costs k on k.item_id = e.i::uuid), '550 1100', 'units sent back take nothing');
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 2, 100))); perform tests.clm_new(r, v, '[[1, 2]]');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 50), null, 'value')));
  return next is(tests.dst_e(d), '5113:50.00:0.00,5121:0.00:50.00', 'every unit claimed: a loss');
  return next is((select count(*)::int from private.expense_distribution_shares h join private.expense_distribution_sources s on s.id = h.source_id where s.distribution_id = d), 0, '... without a share');
  return next is(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 5), null, 'manual', jsonb_build_object('shares', jsonb_build_array(jsonb_build_object('invoice_line_id', tests.rcp_line(v, 1), 'amount', 5))))))) #>> '{detail,errors,0,code}', 'share_line', '... nor by hand');
  perform tests.dst_cancel(r, d);
  return next is((select tests.clm_entry(reversal_entry_id) || coalesce(tests.clm_entry(adjust_entry_id), '') from private.expense_distributions where id = d), '5113:0.00:50.00,5121:50.00:0.00', '... cancelled by its mirror alone');
  return next is(tests.dst_broken(r), null, 'the invariants');
end $$;
