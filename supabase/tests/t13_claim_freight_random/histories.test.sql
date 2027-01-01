-- T013 PR 5a: random histories of an import in dollars: receipts and their undo, sales, returns, price credits, our truck, distributions, claims with their freight (most) and without, answers
-- in parts and their cancels. After EVERY document the invariants (dst_broken, late_broken); after the cancel of a claim or a distribution the same history without it, as dsh_random.
--   frh_01 twenty-five, a fixed seed (by hand, more: select tests.frt_random('any@x.test', seed, number))
-- ["CF", line, qty, ..] a claim with its freight; ["A", k, part, outcome] the answer to a part of what is open of the claim k; ["Z", k] that answer taken back
create or replace function tests.frt_do(h jsonb, op jsonb) returns jsonb language plpgsql as $$
declare r jsonb := h -> 'r'; a text := op ->> 0; v uuid; o numeric; k text := a;
begin
  if a = 'CF' then k := 'C'; v := tests.clm_new(r, (h ->> 'inv')::uuid, (select jsonb_agg(jsonb_build_array(op -> g, op -> (g + 1)) order by g) from generate_series(1, jsonb_array_length(op) - 2, 2) g), tests.frt_with());
  elsif a = 'A' then
    select open_amount into o from public.purchase_claims where id = (h -> 'docs' -> (op ->> 1)::int ->> 'id')::uuid;
    v := (tests.clm_settle(r, tests.clm_spl((h -> 'docs' -> (op ->> 1)::int ->> 'id')::uuid, op ->> 3, nullif(greatest(round(o * (op ->> 2)::numeric, 2), 0.01), o))) #>> '{settlement,id}')::uuid;
  elsif a = 'Z' then perform tests.clm_scancel(r, (h -> 'docs' -> (op ->> 1)::int ->> 'id')::uuid);
  else return tests.dsh_do(h, op); end if;
  return jsonb_set(h, '{docs}', (h -> 'docs') || jsonb_build_array(jsonb_build_object('k', k, 'id', v, 'q', op -> 2, 'i', op -> 1)));
end $$;
-- without the document p_skip: its cancel, and the answers to it with theirs
create or replace function tests.frt_run(h jsonb, p_ops jsonb, p_skip int) returns jsonb language plpgsql as $$
declare o record;
begin
  for o in select e, (n - 1)::int as n from jsonb_array_elements(p_ops) with ordinality q(e, n) order by n loop
    if o.n = p_skip or (o.e ->> 0 in ('X', 'A') and (o.e ->> 1)::int = p_skip) or (o.e ->> 0 = 'Z' and (p_ops -> (o.e ->> 1)::int ->> 1)::int = p_skip) then h := jsonb_set(h, '{docs}', (h -> 'docs') || '[{}]'::jsonb);
    else h := tests.frt_do(h, o.e); end if;
  end loop;
  return h;
end $$;
create or replace function tests.frt_his(r jsonb, p_lines jsonb, p_stock jsonb, p_items int, p_rate numeric) returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); x jsonb := '[]'::jsonb; i int; b jsonb;
begin
  for i in 1 .. p_items loop x := x || to_jsonb(tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'H' || left(md5(random()::text || clock_timestamp()::text), 12))); end loop;
  perform tests.as_postgres();
  b := jsonb_build_object('r', r, 'x', x, 'docs', '[]'::jsonb, 'c0', tests.clm_bal(r, 'cogs'), 'l0', tests.clm_bal(r, 'inventory_loss'), 't0', tests.clm_bal(r, 'purchases_in_transit'), 'g0', tests.clm_bal(r, 'goods_in_transit'), 'k0', tests.clm_bal(r, 'supplier_claims'));
  if p_stock is not null then perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), (x ->> 0)::uuid, (p_stock ->> 0)::numeric, (p_stock ->> 1)::numeric); end if;
  return b || jsonb_build_object('inv', tests.frt_buy(r, (select jsonb_agg(tests.pin_l((x ->> (l ->> 0)::int)::uuid, (l ->> 1)::numeric, (l ->> 2)::numeric) order by n) from jsonb_array_elements(p_lines) with ordinality q(l, n)), p_rate));
end $$;
-- p_late: it begins with goods sold, then a late cost, others bought in their place and, often, the receipt undone: the histories that leave a trace
create or replace function tests.frt_next(h jsonb, p_ops jsonb, p_step int, p_late boolean) returns jsonb language plpgsql as $$
declare k int; o jsonb; q int;
begin
  if p_late and p_step <= 5 then
    q := tests.stk_qty(tests.tr_k(h -> 'r', 'company'), (h -> 'x' ->> 0)::uuid);
    return case p_step when 1 then (select jsonb_build_array('R', l.line_no, greatest(x.open_qty - tests.his_pick(3), 1)) from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.id = x.line_id where x.invoice_id = (h ->> 'inv')::uuid and x.item_id = (h -> 'x' ->> 0)::uuid order by l.line_no limit 1)
      when 2 then case when q >= 1 then jsonb_build_array('S', 0, 1 + tests.his_pick(q)) end when 3 then jsonb_build_array('E', (array[120000, 501370.33, 2680000])[1 + tests.his_pick(3)], (array['value', 'quantity'])[1 + tests.his_pick(2)])
      when 4 then jsonb_build_array('B', 0, 15, 25000) when 5 then case when p_ops -> 0 ->> 0 = 'R' and random() < 0.8 then '["V", 0]'::jsonb end end;
  end if;
  if p_step = 1 and random() < 0.7 or random() < 0.08 then return jsonb_build_array('E', (array[120000, 501370.33, 33.33, 2680000, 1912.45])[1 + tests.his_pick(5)], (array['value', 'quantity'])[1 + tests.his_pick(2)]); end if;
  if random() < 0.15 then
    select e.n - 1 into k from jsonb_array_elements(h -> 'docs') with ordinality e(d, n) where d ->> 'k' = 'C' order by random(), 1 limit 1;
    return case when k is not null then jsonb_build_array('A', k, (array[0.37, 0.5, 0.99, 1])[1 + tests.his_pick(4)], (array['accepted', 'rejected'])[1 + tests.his_pick(2)]) end;
  elsif random() < 0.15 then
    select jsonb_build_array('CF', l.line_no, 1 + tests.his_pick(x.open_qty::int)) into o from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.id = x.line_id where x.invoice_id = (h ->> 'inv')::uuid and x.open_qty > 0 order by random(), l.line_no limit 1; return o;
  elsif random() < 0.12 then
    select e.n - 1 into k from jsonb_array_elements(h -> 'docs') with ordinality e(d, n) where d ->> 'k' = 'A' order by random(), 1 limit 1; return case when k is not null then jsonb_build_array('Z', k) end;
  end if;
  o := tests.dsh_next(h, p_ops, p_step);
  if o ->> 0 = 'E' then return null; elsif o ->> 0 = 'B' then return jsonb_set(o, '{3}', to_jsonb((o ->> 3)::numeric * 250)); end if;      -- goods bought elsewhere at a price of the same size
  return case when o ->> 0 = 'C' and random() < 0.6 then jsonb_set(o, '{0}', '"CF"') else o end;
end $$;
create or replace function tests.frt_random(p_email text, p_seed double precision, p_n int) returns jsonb language plpgsql as $$
declare
  r jsonb; h jsonb; g jsonb; m jsonb; ops jsonb; o jsonb; e int; step int; ni int; ln jsonb; st jsonb; rt numeric; w text; t int; a numeric[]; b numeric[]; d numeric; cmp int := 0; lft int := 0; stp int := 0; cf int := 0; an int := 0; tr int := 0; bad jsonb := '[]'; late boolean;
begin
  perform setseed(p_seed);
  for e in 1 .. p_n loop
    if (e - 1) % 10 = 0 then r := tests.dst_co(p_email || e); end if;
    ni := case when random() < 0.25 then 2 else 1 end; rt := (array[2500, 2500.55, 2613.37])[1 + tests.his_pick(3)];
    st := case when random() < 0.4 then jsonb_build_array((array[5, 20])[1 + tests.his_pick(2)], (array[30000, 33333.33])[1 + tests.his_pick(2)]) end;
    select jsonb_agg(jsonb_build_array(tests.his_pick(ni), 2 + tests.his_pick(11), case when q > 1 and random() < 0.15 then 0 else round((1 + random() * 60)::numeric, 2) end) order by q) into ln from generate_series(1, (array[1, 1, 2, 3])[1 + tests.his_pick(4)]) q;
    h := tests.frt_his(r, ln, st, ni, rt); ops := '[]'; late := random() < 0.35;
    for step in 1 .. 7 + tests.his_pick(12) loop
      o := tests.frt_next(h, ops, step, late);
      continue when o is null;
      begin
        g := tests.frt_do(h, o);
      exception when sqlstate 'P0001' then
        perform tests.as_postgres();
        if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE', 'VALIDATION_FAILED', 'DOCUMENT_NOT_DRAFT', 'INSUFFICIENT_BATCH_QTY', 'RETURN_EXCEEDS_SOLD', 'RETURN_EXCEEDS_REMAINING') or o ->> 0 = 'E' then raise exception '% % after % on % at %', sqlerrm, o, ops, ln, rt; end if;
        continue;
      end;
      h := g; ops := ops || jsonb_build_array(o); stp := stp + 1; cf := cf + (o ->> 0 = 'CF')::int; an := an + (o ->> 0 in ('A', 'Z'))::int;
      w := coalesce(tests.dst_broken(r), tests.late_broken(r));
      if w is not null then return jsonb_build_object('bad', jsonb_build_object('why', w, 'lines', ln, 'stock', st, 'rate', rt, 'ops', ops)); end if;
      tr := tr + (o ->> 0 = 'V' and exists (select 1 from public.item_value_shifts where source_type = 'receipt_note' and source_id = (h -> 'docs' -> (o ->> 1)::int ->> 'id')::uuid))::int;
      continue when o ->> 0 <> 'X';
      t := (o ->> 1)::int; w := tests.his_why(h, ops, t, jsonb_array_length(ops) - 1);
      if w is not null then lft := lft + 1; exit; end if;
      a := tests.his_figs(h); m := tests.frt_his(r, ln, st, ni, rt);
      begin
        m := tests.frt_run(m, ops, t);
      exception when sqlstate 'P0001' then perform tests.as_postgres(); lft := lft + 1; exit;
      end;
      exit when tests.his_why(m, ops, t, jsonb_array_length(ops) - 1) = '1 floor';
      b := tests.his_figs(m);
      select max(abs(coalesce(x, 0) - coalesce(y, 0))) into d from unnest(a, b) u(x, y);
      if d > 0.05 then bad := bad || jsonb_build_object('by', d, 'lines', ln, 'stock', st, 'rate', rt, 'ops', ops, 'have', a, 'want', b); end if;
      cmp := cmp + 1; exit;      -- a second run stands beside it in the same company: the next history starts afresh
    end loop;
  end loop;
  return jsonb_build_object('compared', cmp, 'left', lft, 'steps', stp, 'claims', cf, 'answers', an, 'traces', tr, 'bad', bad);
end $$;
create or replace function tests.test_frh_01_histories() returns setof text language plpgsql as $$
declare v jsonb := tests.frt_random('frh01@x.test', 0.31, 25);
begin
  return next is(v -> 'bad', '[]'::jsonb, 'the invariants after each document, and every undo as if the document had never been: ' || (v - 'bad')::text);
  return next ok((v ->> 'claims')::int >= 12 and (v ->> 'answers')::int >= 6 and (v ->> 'compared')::int >= 4 and (v ->> 'traces')::int >= 3, 'enough claims with their freight, answers, traces and undos among them: ' || (v - 'bad')::text);
end $$;
