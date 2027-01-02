-- T013 PR 5b: random histories of a purchase received later (receipts and their undo, sales, returns, price credits, our truck, distributions, claims with and without their freight, answers in parts and
-- their cancels), and after EVERY document: the cost sheet against the ledger (ico_broken), the report of import expenses (ixe_broken), item profitability and the item card.
--   ich_01 twenty-five imports, a fixed seed      ich_02 twenty-five more, another seed, a price credit early in half of them      (by hand, more: select tests.ich_random('any@x.test', seed, number, credits))
-- The cost of sales, its LEVEL: the ledger's 5111 and item profitability are equal at every moment but for what the report never held: the difference a move itself puts there (goods going at another cost
-- than the average); what goods sent back to a supplier cost us above his credit, and the part of an undo that is theirs (ich_back); a count; the part of a price credit (the accountant). Once the purchase
-- has a credit, the steps that carry its part with them (the credit, a receipt undone, a claim and its cancel) and a count start a new level; example 7's second case pins them (ltx_02).
create or replace function tests.ich_cogs(r jsonb) returns numeric[] language plpgsql as $$
begin return array[tests.clm_bal(r, 'cogs') - (select coalesce(sum(k.cost_diff_amount), 0) from public.stock_move_costs k where k.company_id = tests.tr_k(r, 'company'))
  + (select coalesce(sum(x.cogs_amount), 0) from public.purchase_returns x where x.company_id = tests.tr_k(r, 'company') and x.kind = 'goods') + tests.ich_back(tests.tr_k(r, 'company')), (tests.ico_prof(r, '{"limit": 5000}') #>> '{totals,cost}')::numeric]; end $$;
-- «the returned units first», reckoned in its own way: undo by undo, and what left beside the returns is counted by the documents that took it
create or replace function tests.ich_back(c uuid) returns numeric language plpgsql as $$
declare u record; v numeric := 0; own numeric; q numeric; oth numeric; a numeric;
begin
  for u in select h.*, o.created_at as since, o.received_qty as rq from public.item_value_shifts h join public.item_value_shifts o on o.source_id = h.source_id and o.source_type = h.source_type and o.item_id = h.item_id and not o.undo
            where h.company_id = c and h.undo and h.cogs_amount <> 0 loop
    select coalesce(sum(l.base_qty), 0) into q from public.purchase_return_lines l where l.item_id = u.item_id and exists (select 1 from public.stock_moves m where m.source_line_id = l.id and m.source_type = 'purchase_return' and m.created_at > u.since and m.created_at < u.created_at);
    continue when q = 0;
    select - coalesce(sum(m.qty), 0) into oth from public.stock_moves m where m.item_id = u.item_id and m.created_at > u.since and m.created_at < u.created_at and m.move_type in ('sale', 'sale_return', 'write_off', 'write_off_reversal', 'count_adjust');
    oth := oth + (select coalesce(sum(g.qty), 0) from public.stock_reservation_moves g where g.item_id = u.item_id and g.created_at > u.since and g.created_at < u.created_at and g.kind in ('reserve', 'release'));
    select sum(round(s.cogs_amount * (1 - (select coalesce(sum(n.base_qty), 0) from public.receipt_note_lines n join public.receipt_notes t on t.id = n.note_id and t.status = 'reversed' and t.reversed_at > u.since and t.reversed_at < u.created_at
                                                join public.stock_moves i on i.id = n.stock_move_id and i.created_at < u.since where n.invoice_line_id = s.line_id) / nullif(s.arrived_qty, 0)), 2)),
           q * sum(s.amount) / (u.rq + sum(s.open_qty)) into own, a
      from public.purchase_cost_spreads s join public.purchase_invoice_lines l on l.id = s.line_id where s.source_id = u.source_id and not s.undo and l.item_id = u.item_id;
    own := - u.cogs_amount - coalesce(own, 0); v := v + greatest(case when oth <= 0 then own else least(own, greatest(round(a, 2), round(own * q / (q + oth), 2))) end, 0);
  end loop;
  return v;
end $$;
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
declare r jsonb; h jsonb; g jsonb; ops jsonb; o jsonb; e int; step int; ni int; ln jsonb; st jsonb; rt numeric; w text; b numeric[]; cr boolean; late boolean; i uuid; d numeric := 0; bk int := 0; e0 numeric := 0; stp int := 0; cl int := 0; an int := 0; tr int := 0; cds int := 0; cmp int := 0;
begin
  perform setseed(p_seed);
  for e in 1 .. p_n loop
    if (e - 1) % 10 = 0 then r := tests.dst_co(p_email || e); d := 0; end if;
    ni := case when random() < 0.25 then 2 else 1 end; rt := (array[2500, 2500.55, 2613.37])[1 + tests.his_pick(3)];
    st := case when random() < 0.4 then jsonb_build_array((array[5, 20])[1 + tests.his_pick(2)], (array[30000, 33333.33])[1 + tests.his_pick(2)]) end;
    select jsonb_agg(jsonb_build_array(tests.his_pick(ni), 2 + tests.his_pick(11), case when q > 1 and random() < 0.15 then 0 else round((1 + random() * 60)::numeric, 2) end) order by q) into ln from generate_series(1, (array[1, 1, 2, 3])[1 + tests.his_pick(4)]) q;
    h := tests.frt_his(r, ln, st, ni, rt); ops := '[]'; late := random() < 0.35; cr := false;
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
      h := g; ops := ops || jsonb_build_array(o); stp := stp + 1; cl := cl + (o ->> 0 in ('C', 'CF'))::int; an := an + (o ->> 0 in ('A', 'Z'))::int; cds := cds + (o ->> 0 = 'D')::int; cr := cr or o ->> 0 = 'D';
      tr := tr + (o ->> 0 = 'V' and exists (select 1 from public.item_value_shifts where source_type = 'receipt_note' and source_id = (h -> 'docs' -> (o ->> 1)::int ->> 'id')::uuid))::int;
      b := tests.ich_cogs(r); w := coalesce(tests.ico_broken(r, (h ->> 'inv')::uuid), tests.ixe_broken(r), tests.ich_card(h));
      if o ->> 0 = 'N' or cr and o ->> 0 in ('D', 'V', 'C', 'CF', 'X') then d := b[1] - b[2];
      elsif w is null then cmp := cmp + 1; w := case when b[1] - b[2] <> d then format('the cost of sales: the ledger %s, item profitability %s, apart before %s', b[1], b[2], d) end; end if;
      if w is not null then return jsonb_build_object('bad', jsonb_build_object('why', w, 'lines', ln, 'stock', st, 'rate', rt, 'ops', ops)); end if;
      bk := bk + (o ->> 0 = 'X' and tests.ich_back(tests.tr_k(r, 'company')) <> e0)::int; e0 := tests.ich_back(tests.tr_k(r, 'company'));
    end loop;
  end loop;
  return jsonb_build_object('bad', null, 'steps', stp, 'claims', cl, 'answers', an, 'traces', tr, 'credits', cds, 'costs', cmp, 'left_out', bk);
end $$;
create or replace function tests.test_ich_01_imports() returns setof text language plpgsql as $$
declare v jsonb := tests.ich_random('ich01@x.test', 0.18, 25);
begin
  return next is(v -> 'bad', 'null'::jsonb, 'after each document: ' || v::text);
  return next ok((v ->> 'claims')::int >= 12 and (v ->> 'answers')::int >= 6 and (v ->> 'traces')::int >= 2 and (v ->> 'costs')::int >= 100 and (v ->> 'left_out')::int >= 1, 'enough claims, answers, traces and returns before an undo among them: ' || v::text);
end $$;
create or replace function tests.test_ich_02_credits() returns setof text language plpgsql as $$
declare v jsonb := tests.ich_random('ich02@x.test', 0.57, 25, true);
begin
  return next is(v -> 'bad', 'null'::jsonb, 'with price credits, after each document: ' || v::text);
  return next ok((v ->> 'claims')::int >= 12 and (v ->> 'credits')::int >= 10 and (v ->> 'left_out')::int >= 1, 'enough claims, credits and returns before an undo among them: ' || v::text);
end $$;
