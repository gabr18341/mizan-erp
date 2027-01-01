-- T013 PR 4a: the random histories of distributions and claims (see histories.test.sql).   dsh_04 .. dsh_07 fifty each
-- one random document: PR 3's, with a distribution among them
-- p_truck: our own truck is often sent after a distribution, and the undo comes while it is on the road
create or replace function tests.dsh_next(h jsonb, p_ops jsonb, p_step int, p_truck boolean default false)
returns jsonb language plpgsql as $$
declare k int; q int;
begin
  if p_truck and p_step = 1 then
    select jsonb_build_array('R', l.line_no, x.open_qty) into p_ops from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.id = x.line_id where x.invoice_id = (h ->> 'inv')::uuid order by l.line_no limit 1; return p_ops;
  elsif p_truck and p_step = 2 then return jsonb_build_array('E', (array[120, 501.37, 1000])[1 + tests.his_pick(3)], (array['value', 'quantity'])[1 + tests.his_pick(2)]);
  elsif p_truck and (p_step = 3 or random() < 0.15) then
    k := tests.his_pick(jsonb_array_length(h -> 'x')); q := tests.stk_qty(tests.tr_k(h -> 'r', 'company'), (h -> 'x' ->> k)::uuid); return case when q > 0 then jsonb_build_array('T', k, 1 + tests.his_pick(q)) end;
  elsif p_truck and random() < 0.35 then
    select e.n - 1 into k from jsonb_array_elements(h -> 'docs') with ordinality e(d, n) where d ->> 'k' = 'E' order by random(), 1 limit 1; return jsonb_build_array('X', k);
  end if;
  if random() < 0.16 then return jsonb_build_array('E', (array[120, 501.37, 33.33, 1000])[1 + tests.his_pick(4)], (array['value', 'quantity'])[1 + tests.his_pick(2)]); end if;
  if random() < (case when p_step > 7 then 0.3 else 0.08 end) then
    select e.n - 1 into k from jsonb_array_elements(h -> 'docs') with ordinality e(d, n) where d ->> 'k' = 'E' order by random(), 1 limit 1;
    return case when k is not null then jsonb_build_array('X', k) end;
  end if;
  return tests.his_next(h, p_ops, p_step);
end $$;
create or replace function tests.dsh_random(p_email text, p_seed double precision, p_n int, p_truck boolean default false)
returns jsonb language plpgsql as $$
declare
  r jsonb; h jsonb; g jsonb; m jsonb; ops jsonb; o jsonb; e int; step int; ni int; ln jsonb; st jsonb; w text; n int; t int; a numeric[]; b numeric[]; d numeric;
  cmp int := 0; lft int := 0; stp int := 0; trk int := 0; held int := 0; rd numeric; nxt jsonb := '[]'; bad jsonb := '[]';
begin
  perform setseed(p_seed);
  for e in 1 .. p_n loop
    if (e - 1) % 10 = 0 then r := tests.dst_co(p_email || e); end if;
    ni := case when random() < 0.25 then 2 else 1 end;
    st := case when random() < 0.4 then jsonb_build_array((array[5, 20])[1 + tests.his_pick(2)], (array[100, 33.33])[1 + tests.his_pick(2)]) end;
    select jsonb_agg(jsonb_build_array(tests.his_pick(ni), 2 + tests.his_pick(11), round((1 + random() * case when p_truck then 60 else 250 end)::numeric, 2))) into ln from generate_series(1, (array[1, 1, 2, 3])[1 + tests.his_pick(4)]);
    h := tests.his_new(r, ln, 0, st, ni) || jsonb_build_object('k0', tests.clm_bal(r, 'supplier_claims')); ops := '[]';
    nxt := '[]';
    for step in 1 .. 6 + tests.his_pick(12) loop
      if jsonb_array_length(nxt) > 0 then o := nxt -> 0; nxt := nxt - 0; else o := tests.dsh_next(h, ops, step, p_truck); end if;
      continue when o is null;
      begin
        g := tests.dsh_do(h, o);
      exception when sqlstate 'P0001' then
        perform tests.as_postgres();
        if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE', 'VALIDATION_FAILED', 'DOCUMENT_NOT_DRAFT', 'INSUFFICIENT_BATCH_QTY', 'RETURN_EXCEEDS_SOLD', 'RETURN_EXCEEDS_REMAINING') or o ->> 0 = 'E' then raise exception '% % after % on %', sqlerrm, o, ops, ln; end if;
        -- an undo our truck stops: the trucks are received, and then it goes
        if p_truck and o ->> 0 = 'X' and sqlerrm = 'IN_USE' then
          held := held + 1;
          select coalesce(jsonb_agg(jsonb_build_array('I', q.n - 1) order by q.n), '[]') into nxt from jsonb_array_elements(ops) with ordinality q(x, n) where q.x ->> 0 = 'T' and not ops @> jsonb_build_array(jsonb_build_array('I', q.n - 1));
          nxt := case when nxt = '[]' then nxt else nxt || jsonb_build_array(o) end;
        end if;
        continue;
      end;
      h := g; ops := ops || jsonb_build_array(o); n := jsonb_array_length(ops) - 1; stp := stp + 1;
      w := tests.dst_broken(r);
      if w is not null then return jsonb_build_object('bad', jsonb_build_object('why', w, 'lines', ln, 'stock', st, 'ops', ops)); end if;
      continue when o ->> 0 <> 'X';
      t := (o ->> 1)::int; w := tests.his_why(h, ops, t, n);
      -- a stock worth nothing is left out as the floor's work; with the truck on the road and nothing gone it is the undo's own, and it is compared
      select coalesce(sum(sb.qty), 0) into rd from public.stock_balances sb join public.warehouses wh on wh.id = sb.warehouse_id and wh.kind = 'transit' where sb.item_id in (select x::uuid from jsonb_array_elements_text(h -> 'x') x);
      if w = '1 floor' and rd > 0 and not exists (select 1 from jsonb_array_elements(ops) x where x ->> 0 in ('S', 'U', 'W', 'P', 'N', 'V', 'K')) then w := null; end if;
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
      cmp := cmp + 1; if ops::text like '%"T"%' then trk := trk + 1; end if;
      exit;      -- a second run stands beside it in the same company: the next history starts afresh
    end loop;
  end loop;
  return jsonb_build_object('compared', cmp, 'left', lft, 'steps', stp, 'truck', trk, 'held', held, 'bad', bad);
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
