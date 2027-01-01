-- T013 PR 3: random histories around one purchase received later, a fixed seed each. After EVERY document the invariants (tests.clm_broken); after the cancel of a claim the SAME
-- history is run again without that claim, and stock item by item, 5111, 5113, 1144 and the supplier must be the same, within 0.05 (design §4.6, 11). A cancel is compared only
-- where quantities alone can tell what left (tests.his_why, the rule of §4.4-F «What the replay may compare»); at the first that is not compared the history ends.
-- The finer faults are caught by the pinned histories (pins.test.sql), not here. By hand, more of them: scripts/t13-histories.sh.
--   clr_01 .. clr_04 fifty histories each. The seeds are chosen: with the undo replaced by a plain new split of today, clr_02 and clr_03 fail

-- the item of a document of the history
create or replace function tests.his_item(h jsonb, p_ops jsonb, j int)
returns uuid language sql stable as $$
  select case when o ->> 0 in ('S', 'U', 'W', 'T', 'B', 'N') then (h -> 'x' ->> (o ->> 1)::int)::uuid
              when o ->> 0 = 'P' then (select item_id from public.purchase_invoice_lines where invoice_id = (h ->> 'inv')::uuid and line_no = (o ->> 1)::int)
              when o ->> 0 in ('G', 'K', 'I') then tests.his_item(h, p_ops, (o ->> 1)::int) end from (select p_ops -> j as o) q $$;

-- why the cancel n of the claim t is NOT compared, or null. Points 1-6 of the design; the two parts marked † there are of another document and are read for every item
create or replace function tests.his_why(h jsonb, p_ops jsonb, t int, n int)
returns text language plpgsql as $$
declare
  inv uuid := (h ->> 'inv')::uuid; src uuid := (h -> 'docs' -> t ->> 'id')::uuid; s record; j int; k int; o jsonb; a text; i uuid; q numeric; v_leaves int[]; b int; z int; y numeric; ld numeric; g int;
  lots jsonb; l record; v_out jsonb; v_undone int[] := '{}'; v_exact boolean; v_back int;
begin
  perform tests.as_postgres();
  -- 1. the engine's floor of zero: a shortfall of value booked when goods went back at their own cost, or goods left without a value
  if exists (select 1 from public.stock_moves m join public.stock_move_costs c on c.move_id = m.id where m.item_id in (select e::uuid from jsonb_array_elements_text(h -> 'x') e) and m.move_type = 'purchase_return' and coalesce(c.cost_diff_amount, 0) <> 0)
     or exists (select 1 from public.item_costs c where c.item_id in (select e::uuid from jsonb_array_elements_text(h -> 'x') e) and c.stock_value_base = 0 and tests.stk_qty(tests.tr_k(h -> 'r', 'company'), c.item_id) > 0) then return '1 floor'; end if;
  -- † of any item, from the first step
  for j in 0 .. n - 1 loop
    if p_ops -> j ->> 0 = 'X' then v_undone := v_undone || j; end if;
  end loop;
  foreach b in array v_undone loop
    k := (p_ops -> b ->> 1)::int;
    for j in b + 1 .. n - 1 loop
      if p_ops -> j ->> 0 = 'G' and (p_ops -> j ->> 1)::int between k + 1 and b then return '3 back after another undo'; end if;
      if p_ops -> j ->> 0 in ('S', 'U', 'W', 'P') then
        for z in 0 .. b loop
          if p_ops -> z ->> 0 = 'T' and tests.his_item(h, p_ops, z) = tests.his_item(h, p_ops, j)
             and not exists (select 1 from generate_series(z, b) x where p_ops -> x ->> 0 = 'I' and (p_ops -> x ->> 1)::int = z) then return '6 truck at another undo'; end if;
        end loop;
      end if;
    end loop;
  end loop;
  for s in select * from public.item_value_shifts v where v.source_id = src and not v.undo loop
    i := s.item_id;
    v_leaves := array(select x from generate_series(t + 1, n - 1) x where p_ops -> x ->> 0 in ('S', 'U', 'W', 'P') and tests.his_item(h, p_ops, x) = i);
    lots := '[]'; v_out := '{}';
    if s.kept_qty > 0 then lots := lots || jsonb_build_object('l', s.inventory_amount / s.kept_qty, 'q', s.kept_qty); end if;
    if s.pool_qty + s.own_transit_qty > s.kept_qty then lots := tests.his_lot(lots, 0, s.pool_qty + s.own_transit_qty - s.kept_qty); end if;
    for j in t + 1 .. n - 1 loop
      o := p_ops -> j; a := o ->> 0;
      if a = 'N' and tests.his_item(h, p_ops, j) = i then return '1 count'; end if;
      if a = 'W' and tests.his_item(h, p_ops, j) = i and not exists (select 1 from generate_series(j, n - 1) x where p_ops -> x ->> 0 = 'G' and (p_ops -> x ->> 1)::int = j) then return '1 write-off'; end if;
      if a = 'T' and tests.his_item(h, p_ops, j) = i and exists (select 1 from unnest(v_leaves) x where x > j) then return '6 truck'; end if;
      if a in ('G', 'K') and tests.his_item(h, p_ops, j) = i then
        k := (o ->> 1)::int;
        if a = 'G' and k > t and exists (select 1 from unnest(v_leaves) x where x > k and x < j) then return '3 came back after others left'; end if;
        if a = 'K' and k < t and cardinality(v_leaves) > 0 then return '4 purchase'; end if;
        if a = 'K' and k > t and exists (select 1 from unnest(v_leaves) x where x > k and x < j) then return '5 purchase'; end if;
      end if;
      if a = 'V' and exists (select 1 from public.receipt_note_lines where note_id = (h -> 'docs' -> (o ->> 1)::int ->> 'id')::uuid and item_id = i) then
        k := (o ->> 1)::int;
        if k > t and exists (select 1 from unnest(v_leaves) x where x > k and x < j) then return '5 note'; end if;
        if k < t and cardinality(v_leaves) > 0 then
          -- the exact case: all that had arrived was still held, alone and with one load, and nothing had left before the reversal
          v_exact := s.kept_qty = s.received_qty and s.pool_qty + s.own_transit_qty = s.kept_qty and not exists (select 1 from unnest(v_leaves) x where x < j)
            and (select coalesce(max(c.amount / c.live_qty) - min(c.amount / c.live_qty), 0) < 1.0 / 150 from public.purchase_cost_spreads c join public.purchase_invoice_lines pl on pl.id = c.line_id where c.source_id = src and not c.undo and pl.item_id = i and c.arrived_qty > 0)
            and not exists (select 1 from generate_series(0, t - 1) x join public.receipt_note_lines nl on p_ops -> x ->> 0 = 'R' and nl.note_id = (h -> 'docs' -> x ->> 'id')::uuid and nl.item_id = i
                             where not exists (select 1 from public.purchase_cost_spreads c where c.source_id = src and not c.undo and c.line_id = nl.invoice_line_id));
          if not v_exact then return '4 note'; end if;
        end if;
      end if;
      -- 2. the loads of the pool: whatever leaves finds one
      if a = 'R' then
        for l in select nl.base_qty as q, coalesce(c.amount / c.live_qty, 0) as ld from public.receipt_note_lines nl left join public.purchase_cost_spreads c on c.source_id = src and not c.undo and c.line_id = nl.invoice_line_id
                  where nl.note_id = (h -> 'docs' -> j ->> 'id')::uuid and nl.item_id = i order by nl.line_no loop lots := tests.his_lot(lots, l.ld, l.q); end loop;
      elsif a = 'V' then
        for l in select nl.base_qty as q, coalesce(c.amount / c.live_qty, 0) as ld from public.receipt_note_lines nl left join public.purchase_cost_spreads c on c.source_id = src and not c.undo and c.line_id = nl.invoice_line_id
                  where nl.note_id = (h -> 'docs' -> (o ->> 1)::int ->> 'id')::uuid and nl.item_id = i order by nl.line_no loop lots := tests.his_off(lots, l.ld, l.q); end loop;
      elsif tests.his_item(h, p_ops, j) = i then
        if a = 'B' then lots := tests.his_lot(lots, 0, (o ->> 2)::numeric);
        elsif a = 'K' then lots := tests.his_off(lots, 0, (h -> 'docs' -> (o ->> 1)::int ->> 'q')::numeric);
        elsif a in ('S', 'U', 'W', 'P') then
          select count(*), max((x ->> 'l')::numeric) into g, ld from jsonb_array_elements(lots) x where (x ->> 'q')::numeric > 0;
          if g > 1 then return '2 mixed pool'; end if;
          lots := tests.his_off(lots, coalesce(ld, 0), (o ->> 2)::numeric); v_out := v_out || jsonb_build_object(j::text, coalesce(ld, 0));
        elsif a = 'G' then lots := tests.his_lot(lots, case when (o ->> 1)::int > t then (v_out ->> (o ->> 1))::numeric else 0 end, (o ->> 2)::numeric);
        end if;
      end if;
    end loop;
    -- 6. in our truck at the claim
    if s.own_transit_qty > 0 and cardinality(v_leaves) > 0 then return '6 truck'; end if;
  end loop;
  return null;
end $$;
-- units of one load into the pool (two loads are the same within 1/150 a unit: shares are rounded to the piastre), and out of it, the nearest load first
create or replace function tests.his_lot(p_lots jsonb, p_load numeric, p_q numeric)
returns jsonb language plpgsql as $$
declare k int;
begin
  select (n - 1)::int into k from jsonb_array_elements(p_lots) with ordinality z(e, n) where abs((e ->> 'l')::numeric - p_load) < 1.0 / 150 order by n limit 1;
  return case when k is null then p_lots || jsonb_build_object('l', p_load, 'q', p_q) else jsonb_set(p_lots, array[k::text, 'q'], to_jsonb((p_lots -> k ->> 'q')::numeric + p_q)) end;
end $$;
create or replace function tests.his_off(p_lots jsonb, p_load numeric, p_q numeric)
returns jsonb language plpgsql as $$
declare z record; y numeric;
begin
  for z in select (n - 1)::int as k, (e ->> 'q')::numeric as q from jsonb_array_elements(p_lots) with ordinality w(e, n) order by abs((e ->> 'l')::numeric - p_load), n loop
    y := least(p_q, z.q); p_q := p_q - y; p_lots := jsonb_set(p_lots, array[z.k::text, 'q'], to_jsonb(z.q - y));
  end loop;
  return p_lots;
end $$;
-- the figures two runs of a history are compared by
create or replace function tests.his_figs(h jsonb)
returns numeric[] language sql stable as $$
  select array(select coalesce(k.stock_value_base, 0)      -- and what of it is in our own truck: ours, at the average of the day it left
                      + coalesce((select - sum(c.cost_amount) from public.stock_moves m join public.stock_move_costs c on c.move_id = m.id join public.stock_transfers t on t.id = m.source_id and t.status = 'sent'
                                   where m.item_id = e.i::uuid and m.source_type = 'stock_transfer' and m.move_type = 'transfer_out'), 0)
                 from jsonb_array_elements_text(h -> 'x') with ordinality e(i, n) left join public.item_costs k on k.item_id = e.i::uuid order by n)
         || array[tests.clm_bal(h -> 'r', 'cogs') - (h ->> 'c0')::numeric, tests.clm_bal(h -> 'r', 'inventory_loss') - (h ->> 'l0')::numeric, tests.his_1144(h), tests.clm_bal(h -> 'r', 'supplier_claims') - (h ->> 'k0')::numeric, (select coalesce(sum(total), 0) from public.purchase_returns where original_invoice_id = (h ->> 'inv')::uuid and status = 'posted')] $$;

create or replace function tests.his_pick(n int) returns int language sql volatile as $$ select floor(random() * n)::int $$;
-- one random document that could be posted, or null. Rows are put in order first, then drawn: one seed, one history
create or replace function tests.his_next(h jsonb, p_ops jsonb, p_step int)
returns jsonb language plpgsql as $$
declare
  pool text[] := string_to_array('R,R,S,S,U,G,G,G,G,W,GW,T,I,B,B,K,V,P,D,N,C,C,X' || case when p_step > 9 then ',X,X,X' else '' end, ','); a text; inv uuid := (h ->> 'inv')::uuid; i int := tests.his_pick(jsonb_array_length(h -> 'x')); q numeric; c jsonb; k int; o jsonb;
begin
  a := pool[1 + tests.his_pick(cardinality(pool))];
  q := tests.stk_qty(tests.tr_k(h -> 'r', 'company'), (h -> 'x' ->> i)::uuid);
  if a in ('R', 'C') then
    -- some of the lines that are open, each in part or whole
    select jsonb_build_array(a) || coalesce(jsonb_agg(z.v order by z.n, z.m), '[]'::jsonb) into o
      from (select y.n, m, case m when 1 then to_jsonb(y.line_no) else to_jsonb(case when random() < 0.7 then 1 + tests.his_pick(y.open_qty::int) else y.open_qty::int end) end as v
              from (select l.line_no, l.open_qty, row_number() over (order by random(), l.line_no) as n, count(*) over () as cnt
                      from (select l.line_no, x.open_qty from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.id = x.line_id where x.invoice_id = inv and x.open_qty > 0 order by l.line_no) l) y, generate_series(1, 2) m where y.n <= 1 + tests.his_pick(2)) z;
    return case when jsonb_array_length(o) > 1 then o end;
  elsif a in ('S', 'U', 'W', 'T') then return case when q >= 1 then jsonb_build_array(a, i, case when random() < 0.85 then 1 + tests.his_pick(q::int) else q::int end) end;
  elsif a = 'B' then return jsonb_build_array('B', i, 1 + tests.his_pick(12), (array[100, 110, 90])[1 + tests.his_pick(3)]);
  elsif a = 'N' then return case when q > 2 and random() < 0.4 then jsonb_build_array('N', i, (array[-2, -1, 1, 2])[1 + tests.his_pick(4)]) end;
  elsif a = 'D' then return case when random() < 0.4 then jsonb_build_array('D', 1 + tests.his_pick(300)) end;
  elsif a = 'P' then
    select l.line_no into k from (select l.line_no from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.id = x.line_id where x.invoice_id = inv and x.received_qty > 0 order by l.line_no) l order by random(), 1 limit 1;
    return case when k is not null and random() < 0.6 then jsonb_build_array('P', k, 1 + tests.his_pick(4)) end;
  end if;
  -- of an earlier document
  select e.n - 1 into k from jsonb_array_elements(h -> 'docs') with ordinality e(d, n)
   where d ->> 'k' = any (case a when 'G' then array['S', 'U'] when 'GW' then array['W'] when 'I' then array['T'] when 'K' then array['B'] when 'V' then array['R'] else array['C'] end) order by random(), 1 limit 1;
  return case when k is null then null when a = 'G' then jsonb_build_array('G', k, 1 + tests.his_pick((h -> 'docs' -> k ->> 'q')::int)) when a = 'GW' then jsonb_build_array('G', k, (h -> 'docs' -> k ->> 'q')::int) else jsonb_build_array(a, k) end;
end $$;

-- p_n histories from a seed: {compared, left, bad: [..]}
create or replace function tests.his_random(p_email text, p_seed double precision, p_n int)
returns jsonb language plpgsql as $$
declare
  r jsonb; h jsonb; g jsonb; m jsonb; ops jsonb; o jsonb; e int; step int; ni int; v_lines jsonb; v_car numeric; v_stock jsonb; w text; n int; t int; a numeric[]; b numeric[]; d numeric;
  res jsonb := '{"compared": 0, "left": 0, "steps": 0}'; bad jsonb := '[]';
begin
  perform setseed(p_seed);
  for e in 1 .. p_n loop
    if (e - 1) % 10 = 0 then r := tests.his_co(p_email || e); end if;
    ni := case when random() < 0.25 then 2 else 1 end;
    v_stock := case when random() < 0.4 then jsonb_build_array((array[5, 20])[1 + tests.his_pick(2)], (array[100, 33.33])[1 + tests.his_pick(2)]) end;
    select jsonb_agg(jsonb_build_array(tests.his_pick(ni), 2 + tests.his_pick(11), round((1 + random() * 250)::numeric, 2))) into v_lines from generate_series(1, (array[1, 1, 2, 3])[1 + tests.his_pick(4)]);
    v_car := (array[120, 501.37, 0])[1 + tests.his_pick(3)];
    h := tests.his_new(r, v_lines, v_car, v_stock, ni) || jsonb_build_object('k0', tests.clm_bal(r, 'supplier_claims')); ops := '[]';
    for step in 1 .. 6 + tests.his_pick(14) loop
      o := tests.his_next(h, ops, step);
      continue when o is null;
      begin
        g := tests.his_do(h, o);
      exception when sqlstate 'P0001' then
        perform tests.as_postgres();
        if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE', 'VALIDATION_FAILED', 'DOCUMENT_NOT_DRAFT', 'INSUFFICIENT_BATCH_QTY', 'RETURN_EXCEEDS_SOLD', 'RETURN_EXCEEDS_REMAINING') then raise exception '% % after % on % %', sqlerrm, o, ops, v_lines, v_car; end if;
        continue;
      end;
      h := g; ops := ops || jsonb_build_array(o); n := jsonb_array_length(ops) - 1;
      res := jsonb_set(res, '{steps}', to_jsonb((res ->> 'steps')::int + 1));
      w := tests.clm_broken(r);
      if w is not null then return res || jsonb_build_object('bad', jsonb_build_object('why', w, 'lines', v_lines, 'carriage', v_car, 'stock', v_stock, 'ops', ops)); end if;
      continue when o ->> 0 <> 'X';
      t := (o ->> 1)::int;
      w := tests.his_why(h, ops, t, n);
      if w is not null then
        res := jsonb_set(res, '{left}', to_jsonb((res ->> 'left')::int + 1));
        exit;
      end if;
      a := tests.his_figs(h);
      m := tests.his_new(r, v_lines, v_car, v_stock, ni) || jsonb_build_object('k0', tests.clm_bal(r, 'supplier_claims'));
      begin
        m := tests.his_run(m, ops, t);
      exception when sqlstate 'P0001' then      -- without the claim the history is not possible
        perform tests.as_postgres();
        res := jsonb_set(res, '{left}', to_jsonb((res ->> 'left')::int + 1));
        exit;
      end;
      exit when tests.his_why(m, ops, t, n) = '1 floor';
      b := tests.his_figs(m);
      select max(abs(coalesce(x, 0) - coalesce(y, 0))) into d from unnest(a, b) u(x, y);
      if d > 0.05 then bad := bad || jsonb_build_object('by', d, 'lines', v_lines, 'carriage', v_car, 'stock', v_stock, 'ops', ops, 'have', a, 'want', b); end if;
      res := jsonb_set(res, '{compared}', to_jsonb((res ->> 'compared')::int + 1));
      -- the second run's open claim, if any, is of the same company: its 1156 is part of what the next step is compared with
      h := h || jsonb_build_object('k0', (h ->> 'k0')::numeric + tests.clm_bal(r, 'supplier_claims') - (m ->> 'k0')::numeric, 'c0', (h ->> 'c0')::numeric + tests.clm_bal(r, 'cogs') - (m ->> 'c0')::numeric,
             'l0', (h ->> 'l0')::numeric + tests.clm_bal(r, 'inventory_loss') - (m ->> 'l0')::numeric, 't0', (h ->> 't0')::numeric + tests.clm_bal(r, 'purchases_in_transit') - (m ->> 't0')::numeric,
             'g0', (h ->> 'g0')::numeric + tests.clm_bal(r, 'goods_in_transit') - (m ->> 'g0')::numeric);
    end loop;
  end loop;
  return res || jsonb_build_object('bad', bad);
end $$;
create or replace function tests.clr_run(p_email text, p_seed double precision)
returns setof text language plpgsql as $$
declare v jsonb := tests.his_random(p_email, p_seed, 50);
begin
  return next is(v -> 'bad', '[]'::jsonb, format('50 histories, %s documents: the invariants after each; %s cancels of a claim as if it had never been, %s not compared', v ->> 'steps', v ->> 'compared', v ->> 'left'));
  return next ok((v ->> 'compared')::int >= 8, 'and enough of them were compared: ' || (v ->> 'compared'));
end $$;
create or replace function tests.test_clr_01_random() returns setof text language plpgsql as $$ begin return query select * from tests.clr_run('clr01@x.test', 0.11); end $$;
create or replace function tests.test_clr_02_random() returns setof text language plpgsql as $$ begin return query select * from tests.clr_run('clr02@x.test', 0.47); end $$;
create or replace function tests.test_clr_03_random() returns setof text language plpgsql as $$ begin return query select * from tests.clr_run('clr03@x.test', 0.83); end $$;
create or replace function tests.test_clr_04_random() returns setof text language plpgsql as $$ begin return query select * from tests.clr_run('clr04@x.test', 0.59); end $$;
