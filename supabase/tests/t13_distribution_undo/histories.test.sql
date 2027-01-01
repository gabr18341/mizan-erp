-- T013 PR 4a: the undo of a distribution by histories: pinned ones (the brief, §6), and random ones beside claims (the generator of t13_value, with distributions).
--   dsh_01 the accepted differences b, c, d      dsh_02 exact ones      dsh_03 returned units; nothing kept; two distributions      dsh_04 .. dsh_07 fifty random histories each
-- ["E", amount, basis, {days back}?] distribute an expense; ["X", k] cancels the claim or the distribution k; ["Q", item, +-qty] a real stock count
create or replace function tests.dsh_do(h jsonb, op jsonb)
returns jsonb language plpgsql as $$
declare r jsonb := h -> 'r'; a text := op ->> 0; v uuid; d jsonb := case when op ->> 0 = 'X' then h -> 'docs' -> (op ->> 1)::int end;
begin
  if a = '-' then null;
  elsif a = 'E' then v := tests.dst_new(r, (h ->> 'inv')::uuid, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', (op ->> 1)::numeric), null, op -> 2)));
  elsif a = 'Q' then perform tests.dsh_count(r, (h -> 'x' ->> (op ->> 1)::int)::uuid, (op ->> 2)::numeric);
  elsif a = 'X' and d ->> 'k' = 'E' then perform tests.dst_cancel(r, (d ->> 'id')::uuid);
  else return tests.his_do(h, op); end if;
  return jsonb_set(h, '{docs}', (h -> 'docs') || jsonb_build_array(jsonb_build_object('k', a, 'id', v, 'q', op -> 2, 'i', op -> 1)));
end $$;
create or replace function tests.dsh_run(h jsonb, p_ops jsonb, p_skip int default null)
returns jsonb language plpgsql as $$
declare o record;
begin
  for o in select e, (n - 1)::int as n from jsonb_array_elements(p_ops) with ordinality q(e, n) order by n loop
    if o.n = p_skip or (o.e ->> 0 = 'X' and (o.e ->> 1)::int = p_skip) then h := jsonb_set(h, '{docs}', (h -> 'docs') || '[{}]'::jsonb);
    else h := tests.dsh_do(h, o.e); end if;
  end loop;
  return h;
end $$;
-- a real stock count of one item that finds p_diff more or less than the books say
create or replace function tests.dsh_count(r jsonb, p_item uuid, p_diff numeric)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); n uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  n := (public.stock_count_start(c, tests.tr_k(r, 'w'), jsonb_build_object('item_ids', jsonb_build_array(p_item))) ->> 'id')::uuid;
  perform public.stock_count_record(c, n, jsonb_build_array(jsonb_build_object('item_id', p_item, 'counted_qty', tests.stk_qty(c, p_item) + p_diff)));
  perform public.stock_count_submit(c, n); perform public.stock_count_post(c, n); perform tests.as_postgres();
end $$;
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
      ('[["E",120,"quantity"],["R",1,6],["E",60,"quantity"],["S",0,3],["X",0],["R",1,6],["X",2]]', '900 / 300', 0), ('[["R",1,10],["T",0,4],["E",120,"quantity"],["X",2]]', '1000 / 0', 200)) z(ops, fig, t) loop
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

-- one random document: PR 3's, with a distribution among them
create or replace function tests.dsh_next(h jsonb, p_ops jsonb, p_step int)
returns jsonb language plpgsql as $$
declare k int;
begin
  if random() < 0.16 then return jsonb_build_array('E', (array[120, 501.37, 33.33, 1000])[1 + tests.his_pick(4)], (array['value', 'quantity'])[1 + tests.his_pick(2)]); end if;
  if random() < (case when p_step > 7 then 0.3 else 0.08 end) then
    select e.n - 1 into k from jsonb_array_elements(h -> 'docs') with ordinality e(d, n) where d ->> 'k' = 'E' order by random(), 1 limit 1;
    return case when k is not null then jsonb_build_array('X', k) end;
  end if;
  return tests.his_next(h, p_ops, p_step);
end $$;
create or replace function tests.dsh_random(p_email text, p_seed double precision, p_n int)
returns jsonb language plpgsql as $$
declare
  r jsonb; h jsonb; g jsonb; m jsonb; ops jsonb; o jsonb; e int; step int; ni int; ln jsonb; st jsonb; w text; n int; t int; a numeric[]; b numeric[]; d numeric;
  cmp int := 0; lft int := 0; stp int := 0; bad jsonb := '[]';
begin
  perform setseed(p_seed);
  for e in 1 .. p_n loop
    if (e - 1) % 10 = 0 then r := tests.dst_co(p_email || e); end if;
    ni := case when random() < 0.25 then 2 else 1 end;
    st := case when random() < 0.4 then jsonb_build_array((array[5, 20])[1 + tests.his_pick(2)], (array[100, 33.33])[1 + tests.his_pick(2)]) end;
    select jsonb_agg(jsonb_build_array(tests.his_pick(ni), 2 + tests.his_pick(11), round((1 + random() * 250)::numeric, 2))) into ln from generate_series(1, (array[1, 1, 2, 3])[1 + tests.his_pick(4)]);
    h := tests.his_new(r, ln, 0, st, ni) || jsonb_build_object('k0', tests.clm_bal(r, 'supplier_claims')); ops := '[]';
    for step in 1 .. 6 + tests.his_pick(12) loop
      o := tests.dsh_next(h, ops, step);
      continue when o is null;
      begin
        g := tests.dsh_do(h, o);
      exception when sqlstate 'P0001' then
        perform tests.as_postgres();
        if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE', 'VALIDATION_FAILED', 'DOCUMENT_NOT_DRAFT', 'INSUFFICIENT_BATCH_QTY', 'RETURN_EXCEEDS_SOLD', 'RETURN_EXCEEDS_REMAINING') or o ->> 0 = 'E' then raise exception '% % after % on %', sqlerrm, o, ops, ln; end if;
        continue;
      end;
      h := g; ops := ops || jsonb_build_array(o); n := jsonb_array_length(ops) - 1; stp := stp + 1;
      w := tests.dst_broken(r);
      if w is not null then return jsonb_build_object('bad', jsonb_build_object('why', w, 'lines', ln, 'stock', st, 'ops', ops)); end if;
      continue when o ->> 0 <> 'X';
      t := (o ->> 1)::int; w := tests.his_why(h, ops, t, n);
      if w is not null then lft := lft + 1; exit; end if;
      a := tests.his_figs(h);
          m := tests.his_new(r, ln, 0, st, ni) || jsonb_build_object('k0', tests.clm_bal(r, 'supplier_claims'));
      begin
        m := tests.dsh_run(m, ops, t);
      exception when sqlstate 'P0001' then perform tests.as_postgres(); lft := lft + 1; exit;
      end;
      exit when tests.his_why(m, ops, t, n) = '1 floor';
      b := tests.his_figs(m);
      select max(abs(coalesce(x, 0) - coalesce(y, 0))) into d from unnest(a, b) u(x, y);
      if d > 0.05 then bad := bad || jsonb_build_object('by', d, 'lines', ln, 'stock', st, 'ops', ops, 'have', a, 'want', b); end if;
      cmp := cmp + 1;
      exit;      -- a second run stands beside it in the same company: the next history starts afresh
    end loop;
  end loop;
  return jsonb_build_object('compared', cmp, 'left', lft, 'steps', stp, 'bad', bad);
end $$;
create or replace function tests.dsh_go(p_email text, p_seed double precision)
returns setof text language plpgsql as $$
declare v jsonb := tests.dsh_random(p_email, p_seed, 50);
begin
  return next is(v -> 'bad', '[]'::jsonb, format('50 histories, %s documents: the invariants after each; %s undos as if the document had never been, %s not compared', v ->> 'steps', v ->> 'compared', v ->> 'left'));
  return next ok((v ->> 'compared')::int >= 8, 'and enough of them were compared: ' || coalesce(v ->> 'compared', 'none'));
end $$;
create or replace function tests.test_dsh_04_random() returns setof text language plpgsql as $$ begin return query select * from tests.dsh_go('dsh04@x.test', 0.21); end $$;
create or replace function tests.test_dsh_05_random() returns setof text language plpgsql as $$ begin return query select * from tests.dsh_go('dsh05@x.test', 0.53); end $$;
create or replace function tests.test_dsh_06_random() returns setof text language plpgsql as $$ begin return query select * from tests.dsh_go('dsh06@x.test', 0.77); end $$;
create or replace function tests.test_dsh_07_random() returns setof text language plpgsql as $$ begin return query select * from tests.dsh_go('dsh07@x.test', 0.35); end $$;
