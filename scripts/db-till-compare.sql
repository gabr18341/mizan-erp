-- T014: what the tills upload, and what the board and the bell say of it, where NO stock count stands, as text without ids and clocks (scripts/db-immediate-compare.sh
-- with COMPARE_SQL and COMPARE_GROUP=pos runs it on a database without T014 and on one with it). By a fixed seed: sales of one to three lines with device clocks
-- behind, right and ahead, refused documents, repeats, prices of the till, batches, negative stock allowed and refused, then the board's decisions. Rolled back.
create table tests.cmp_log (n serial, w text);
create or replace function tests.cmp_pick(p int) returns int language sql volatile as $$ select 1 + floor(random() * p)::int $$;
-- the lines of a document are posted in the order of their items' ids, which are random: the warnings are put in the order of the lines
create or replace function tests.cmp_w(p jsonb) returns text language sql immutable as $$
  select (p || case when jsonb_typeof(p -> 'warnings') = 'array' then jsonb_build_object('warnings', (select coalesce(jsonb_agg(e order by e ->> 'code', (e ->> 'line')::int, regexp_replace(e::text, '[0-9a-f]{8}-[0-9a-f-]{27}', '#', 'g')), '[]'::jsonb)
            from (select case when jsonb_typeof(w -> 'detail' -> 'lines') = 'array' then jsonb_set(w, '{detail,lines}', (select jsonb_agg(l order by (l ->> 'line')::int, (l ->> 'balance')::numeric) from jsonb_array_elements(w -> 'detail' -> 'lines') l)) else w end as e
                    from jsonb_array_elements(p -> 'warnings') w) q)) else '{}'::jsonb end)::text $$;
do $$
declare
  r jsonb; c uuid; h text; i int; j int; ls jsonb; d jsonb; o jsonb; t numeric; q numeric; it text; b uuid; docs jsonb := '[]'; s record; v jsonb; m text; at timestamptz; u text;
begin
  delete from private.rate_limit_rules where scope like 'rpc:%';
  perform setseed(0.14);
  foreach h in array array['1', '2'] loop
    r := tests.pos_new('till' || h || '@x.test'); c := tests.tr_k(r, 'company'); docs := '[]';
    perform tests.dd_cover(c, tests.dd_today() - 3);   -- early in January three days back is a day of the year before
    perform tests.stk_neg_off(c, case h when '1' then 'true' else 'false' end);
    for j in 1..2 loop
      b := tests.stk_batch(c, tests.tr_k(r, 't'), 'B' || j, make_date(2090 + j, 1, 1)); perform tests.tr_stock(r, 'w', 't', 15, 7 + j, b);
    end loop;
    for i in 1..120 loop
      ls := '[]'; t := 0;
      for j in 1..tests.cmp_pick(3) loop
        it := (array['a', 'bi', 'ci', 't', 'sv'])[tests.cmp_pick(5)]; q := tests.cmp_pick(6);
        ls := ls || tests.pos_l(tests.tr_k(r, it), q, 100 * j); t := t + q * 100 * j;
      end loop;
      at := now() + (array['-3 days', '-1 day', '-2 hours', '0', '0', '0', '3 hours', '2 days'])[tests.cmp_pick(8)]::interval;
      d := tests.pos_inv(r, 't1', i, ls, case when random() < 0.08 then t + 1 else t end, case when random() < 0.08 then '[]'::jsonb end, jsonb_build_object('client_created_at', at));
      docs := docs || d;
      if random() < 0.1 then d := docs -> (tests.cmp_pick(jsonb_array_length(docs)) - 1); end if;
      begin
        o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(d)));
        perform tests.as_postgres(); insert into tests.cmp_log (w) values (h || ' upload ' || i || ' ' || tests.cmp_w(o -> 'results' -> 0));
      exception when sqlstate 'P0001' then
        perform tests.as_postgres(); insert into tests.cmp_log (w) values (h || ' upload ' || i || ' refused ' || sqlerrm);
      end;
      perform tests.as_postgres();
    end loop;
    for s in select x.id, x.kind, x.error_code from public.sync_issues x where x.company_id = c order by x.payload ->> 'number', x.kind loop
      u := (array['user', 'mgr_u', 'cash_u'])[tests.cmp_pick(3)];
      begin
        perform tests.as_user(tests.tr_k(r, u));
        v := public.sync_issue_resolve(c, s.id, case when s.kind = 'review' then 'accept' when random() < 0.5 then 'retry' else 'discard' end, null, 'سبب');
        m := tests.cmp_w(v);
      exception when sqlstate 'P0001' then get stacked diagnostics m = pg_exception_detail; m := 'refused ' || sqlerrm || ' ' || m;
      end;
      perform tests.as_postgres();
      insert into tests.cmp_log (w) values (h || ' board ' || u || ' ' || s.kind || ' ' || s.error_code || ' ' || m);
    end loop;
    foreach u in array array['user', 'mgr_u', 'km_u', 'cash_u'] loop
      perform tests.as_user(tests.tr_k(r, u)); v := public.alerts_counts(c); perform tests.as_postgres();
      insert into tests.cmp_log (w) values (h || ' bell ' || u || ' ' || v::text);
    end loop;
    insert into tests.cmp_log (w) values (h || ' company ' || c);
  end loop;
end $$;
create view tests.cmp_co as select n, substr(w, 11)::uuid as id from tests.cmp_log where w like '_ company %';
\pset format unaligned
\pset tuples_only on
select w from tests.cmp_log where w not like '% company %' order by n;
select 'move', i.code, b.batch_no, trim_scale(m.qty), m.move_type, si.number, m.move_date, k.unit_cost_base, k.cost_amount, k.cost_diff_amount, k.rounding_amount
  from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id join public.items i on i.id = m.item_id left join public.batches b on b.id = m.batch_id left join public.sales_invoices si on si.id = m.source_id
 order by (select n from tests.cmp_co o where o.id = m.company_id), si.number, i.code, b.batch_no, m.qty, k.cost_amount, k.unit_cost_base;
select 'balance', i.code, b.batch_no, s.qty from public.stock_balances s join public.items i on i.id = s.item_id left join public.batches b on b.id = s.batch_id order by (select n from tests.cmp_co o where o.id = s.company_id), 2, 3, 4;
select 'cost', i.code, k.avg_cost_base, k.last_cost_base, k.stock_value_base from public.item_costs k join public.items i on i.id = k.item_id order by (select n from tests.cmp_co o where o.id = k.company_id), i.code;
select 'entry', e.number, e.entry_date, e.source_type, e.description, l.line_no, a.code, l.debit, l.credit from public.journal_entries e join public.journal_lines l on l.entry_id = e.id join public.accounts a on a.id = l.account_id
 order by (select n from tests.cmp_co o where o.id = e.company_id), e.number, l.line_no;
select 'issue', x.kind, x.status, x.error_code, x.resolution, tests.cmp_w(x.error_detail) from public.sync_issues x order by (select n from tests.cmp_co o where o.id = x.company_id), x.payload ->> 'number', x.kind;
