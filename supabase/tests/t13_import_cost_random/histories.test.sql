-- T013 PR 5b: random histories of a purchase received later (receipts and their undo, sales, returns, price credits, our truck, distributions, claims with and without their freight, answers in parts and
-- their cancels), and after EVERY document: the cost sheet against the ledger (ico_broken), the report of import expenses (ixe_broken) and the item card.
--   ich_01 twenty-five imports, a fixed seed      ich_02 twenty-five more, another seed, a price credit early in half of them      (by hand, more: select tests.ich_random('any@x.test', seed, number, credits))
-- the card of each item: its changes of value = the shifts of its three sources that moved stock's value; each has a number; one average leads to the next only when nothing moved between, so that is not asked
create or replace function tests.ich_card(h jsonb) returns text language plpgsql as $$
declare x text; v jsonb; n int; a numeric;
begin
  for x in select e from jsonb_array_elements_text(h -> 'x') e loop
    v := tests.ico_card(h -> 'r', x::uuid);
    select count(*), sum(inventory_amount) into n, a from public.item_value_shifts where item_id = x::uuid and source_type <> 'receipt_note' and inventory_amount <> 0;
    if n = 0 and v ? 'value_changes' then return 'the card: a key with nothing in it'; end if;
    if n > 0 and (jsonb_array_length(v -> 'value_changes'), (select sum((y ->> 'amount')::numeric) from jsonb_array_elements(v -> 'value_changes') y)) is distinct from (n, a) then return 'the card: ' || (v -> 'value_changes')::text; end if;
    if exists (select 1 from jsonb_array_elements(v -> 'value_changes') y where y ->> 'number' is null or (y ->> 'amount')::numeric = 0 or y ->> 'avg_after' is null or y ->> 'source_type' = 'receipt_note') then return 'the card: an empty row'; end if;
  end loop;
  return null;
end $$;
create or replace function tests.ich_random(p_email text, p_seed double precision, p_n int, p_credit boolean default false) returns jsonb language plpgsql as $$
declare r jsonb; h jsonb; g jsonb; ops jsonb; o jsonb; e int; step int; ni int; ln jsonb; st jsonb; rt numeric; w text; late boolean; i uuid; stp int := 0; cl int := 0; an int := 0; tr int := 0; cds int := 0;
begin
  perform setseed(p_seed);
  for e in 1 .. p_n loop
    if (e - 1) % 10 = 0 then r := tests.dst_co(p_email || e); end if;
    ni := case when random() < 0.25 then 2 else 1 end; rt := (array[2500, 2500.55, 2613.37])[1 + tests.his_pick(3)];
    st := case when random() < 0.4 then jsonb_build_array((array[5, 20])[1 + tests.his_pick(2)], (array[30000, 33333.33])[1 + tests.his_pick(2)]) end;
    select jsonb_agg(jsonb_build_array(tests.his_pick(ni), 2 + tests.his_pick(11), case when q > 1 and random() < 0.15 then 0 else round((1 + random() * 60)::numeric, 2) end) order by q) into ln from generate_series(1, (array[1, 1, 2, 3])[1 + tests.his_pick(4)]) q;
    h := tests.frt_his(r, ln, st, ni, rt); ops := '[]'; late := random() < 0.35;
    for step in 1 .. 7 + tests.his_pick(12) loop
      o := case when p_credit and step = 4 and e % 2 = 0 then jsonb_build_array('D', round((1 + random() * 20)::numeric, 2)) else tests.frt_next(h, ops, step, late) end;
      -- goods back to a supplier more often than frt_next sends them: ours, or the one of another purchase
      if random() < 0.14 then
        select q.y into o from (select jsonb_build_array('P', l.line_no, 1 + tests.his_pick(4)) as y, l.line_no as n from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.id = x.line_id where x.invoice_id = (h ->> 'inv')::uuid and x.received_qty > 0
          union all select jsonb_build_array('PB', e.n - 1, 1 + tests.his_pick(4)), 100 + e.n from jsonb_array_elements(h -> 'docs') with ordinality e(y, n) where e.y ->> 'k' = 'B') q order by random(), q.n limit 1;
      end if;
      continue when o is null;
      begin
        if o ->> 0 = 'PB' then
          i := (h -> 'docs' -> (o ->> 1)::int ->> 'id')::uuid; perform tests.clm_ret(r, jsonb_build_object('invoice_id', i, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', tests.rcp_line(i, 1), 'qty', o -> 2)))); g := jsonb_set(h, '{docs}', (h -> 'docs') || '[{"k": "PB"}]'::jsonb);
        else g := tests.frt_do(h, o); end if;
      exception when sqlstate 'P0001' then
        perform tests.as_postgres(); if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE', 'VALIDATION_FAILED', 'DOCUMENT_NOT_DRAFT', 'INSUFFICIENT_BATCH_QTY', 'RETURN_EXCEEDS_SOLD', 'RETURN_EXCEEDS_REMAINING') then raise exception '% % after %', sqlerrm, o, ops; end if;
        continue;
      end;
      h := g; ops := ops || jsonb_build_array(o); stp := stp + 1; cl := cl + (o ->> 0 in ('C', 'CF'))::int; an := an + (o ->> 0 in ('A', 'Z'))::int; cds := cds + (o ->> 0 = 'D')::int;
      tr := tr + (o ->> 0 = 'V' and exists (select 1 from public.item_value_shifts where source_type = 'receipt_note' and source_id = (h -> 'docs' -> (o ->> 1)::int ->> 'id')::uuid))::int;
      w := coalesce(tests.ico_broken(r, (h ->> 'inv')::uuid), tests.ixe_broken(r), tests.ich_card(h));
      if w is not null then return jsonb_build_object('bad', jsonb_build_object('why', w, 'lines', ln, 'stock', st, 'rate', rt, 'ops', ops)); end if;
    end loop;
  end loop;
  return jsonb_build_object('bad', null, 'steps', stp, 'claims', cl, 'answers', an, 'traces', tr, 'credits', cds);
end $$;
create or replace function tests.test_ich_01_imports() returns setof text language plpgsql as $$
declare v jsonb := tests.ich_random('ich01@x.test', 0.18, 25);
begin
  return next is(v -> 'bad', 'null'::jsonb, 'after each document: ' || v::text);
  return next ok((v ->> 'claims')::int >= 12 and (v ->> 'answers')::int >= 6 and (v ->> 'traces')::int >= 2 and (v ->> 'steps')::int >= 100, 'enough claims, answers and traces among them: ' || v::text);
end $$;
create or replace function tests.test_ich_02_credits() returns setof text language plpgsql as $$
declare v jsonb := tests.ich_random('ich02@x.test', 0.57, 25, true);
begin
  return next is(v -> 'bad', 'null'::jsonb, 'with price credits, after each document: ' || v::text);
  return next ok((v ->> 'claims')::int >= 12 and (v ->> 'credits')::int >= 10, 'enough claims and credits among them: ' || v::text);
end $$;
