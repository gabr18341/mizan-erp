-- T012: what immediate invoices write and what the reports say of them, as text without ids and clocks, so that two databases can be compared:
-- scripts/db-immediate-compare.sh runs it on one migrated up to T011 and on one with T012. The same documents, by a fixed seed, through the RPCs: purchases, sales
-- in cash, on credit and in dollars, with discounts, a tax, cartons and batches; returns; cancels; transfers; counts; write-offs; with negative stock refused, then allowed,
-- then allowed and refused later, a batch being below zero (review M1: what the other batches hold is still sold and transferred).
-- Needs the test helpers of the groups sales_returns (its bundle holds sales and inventory too). Everything is rolled back.
create table tests.cmp_log (n serial, w text);
create or replace function tests.cmp_pick(p int) returns int language sql volatile as $$ select 1 + floor(random() * p)::int $$;
create or replace function tests.cmp_step(r jsonb)
returns text language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); k int := tests.cmp_pick(20); it text := (array['a', 'a', 'bi', 'ci', 't'])[tests.cmp_pick(5)]; z text := random()::text; u uuid := tests.tr_k(r, 'user');
  q numeric := tests.cmp_pick(9); p numeric := round((20 + random() * 40)::numeric, 2); v jsonb; d uuid; l record; b uuid; ls jsonb; t numeric; x jsonb := '{}'; w text := (array['w', 'w2'])[tests.cmp_pick(2)];
begin
  b := (select id from public.batches where company_id = c and item_id = tests.tr_k(r, 't') order by md5(z || batch_no) limit 1);
  if k <= 5 then
    perform tests.tr_stock(r, w, it, tests.cmp_pick(20), round((7 + random() * 30)::numeric, 4), case when it = 't' then b end);
    return 'buy';
  elsif k <= 13 then
    ls := jsonb_build_array(tests.sinv_l(tests.tr_k(r, it), q, p, case when it = 't' and q > 5 then jsonb_build_object('batch_id', b) when q > 6 then jsonb_build_object('discount', 3.33) else '{}'::jsonb end), tests.sinv_l(tests.tr_k(r, 'a'), tests.cmp_pick(3), 25));
    if random() < 0.3 then x := '{"discount":5.55}'; end if;
    if random() < 0.3 then x := x || jsonb_build_object('invoice_date', tests.dd_today() - 1); end if;
    if k <= 7 then x := x || jsonb_build_object('customer_id', r ->> 'cu'); elsif k <= 10 then x := x || jsonb_build_object('customer_id', r ->> 'cc'); end if;
    x := x || jsonb_build_object('warehouse_id', r ->> w);
    v := tests.sinv_save(r, 'user', tests.sinv_pl(r, ls, null, x)); d := (v ->> 'id')::uuid; t := (v ->> 'total')::numeric;
    perform tests.sinv_save(r, 'user', tests.sinv_pl(r, ls, jsonb_build_array(tests.sinv_p(case when k <= 10 then 'credit' else 'cash' end, t, case when k <= 7 then '{"currency":"USD"}'::jsonb else '{}'::jsonb end)), x) || jsonb_build_object('id', d));
    v := tests.sinv_post(r, 'user', d);
    return 'sell ' || (v ->> 'number') || ' ' || (v ->> 'total') || ' ' || coalesce((select string_agg(e ->> 'code', ',') from jsonb_array_elements(v -> 'warnings') e), '');
  elsif k <= 16 then
    select i.id, i.line_no, i.invoice_id, i.qty - coalesce((select sum(y.qty) from public.sales_return_lines y where y.original_line_id = i.id), 0) as can, i.base_qty, i.net + i.tax_amount as tot, i.qty as sold, o.currency, o.customer_id = tests.tr_k(r, 'cash_cust') as cash into l
      from public.sales_invoice_lines i join public.sales_invoices o on o.id = i.invoice_id where i.company_id = c and o.status = 'posted' order by md5(z || o.number || i.line_no) limit 1;
    if not found or l.can <= 0 then return '-'; end if;
    q := trim_scale(least(l.can, tests.cmp_pick(5)));
    t := round(l.tot * (l.sold - l.can + q) / l.sold, 2) - coalesce((select sum(y.line_total) from public.sales_return_lines y where y.original_line_id = l.id), 0);
    v := tests.sret_post(r, 'user', tests.sret_pl(l.invoice_id, jsonb_build_array(tests.sret_l(l.id, q)), jsonb_build_array(tests.sinv_p(case when l.cash then 'cash' else 'credit' end, t, jsonb_build_object('currency', l.currency)))));
    return 'return ' || (v ->> 'number') || ' ' || (v ->> 'total');
  elsif k = 17 then
    select id, number into l from public.sales_invoices where company_id = c and status = 'posted' order by md5(z || number) limit 1;
    if not found then return '-'; end if;
    perform tests.sinv_cancel(r, 'user', l.id); return 'cancel ' || l.number;
  elsif k = 18 then
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, w), tests.tr_k(r, it), - q, null, case when it = 't' then b end, 'write_off'); return 'write off';
  else
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, w), tests.tr_k(r, it), tests.cmp_pick(7) - 4.5, null, case when it = 't' then b end, 'count_adjust'); return 'count';
  end if;
end $$;
do $$
declare r jsonb; i int; h int; w text; c uuid; m text; b1 uuid; b2 uuid; d uuid; v jsonb;
begin
  for h in 1 .. 3 loop
    -- an invoice's lines move by the ids of their items: the fixture again until the ids are in the order of the codes, so both databases post in one order
    loop
      begin
        r := tests.sinv_new('cmp' || h || '@x.test');
        exit when (r ->> 'a') < (r ->> 'bi') and (r ->> 'bi') < (r ->> 'ci') and (r ->> 'ci') < (r ->> 't');
        raise exception using errcode = 'MZ002', message = 'again';
      exception when sqlstate 'MZ002' then null;
      end;
    end loop;
    c := tests.tr_k(r, 'company');
    perform tests.dd_cover(c, tests.dd_today() - 1);   -- on 1 January yesterday is a day of the year before
    perform tests.stk_neg_off(c, (h > 1)::text);
    update public.customers set credit_limit = 100000000 where company_id = c and not is_cash_customer;
    update public.items set min_stock = 30 where company_id = c and code in ('A1', 'B1');
    insert into public.batches (id, company_id, item_id, batch_no, expiry_date) select format('00000000-0000-4000-8000-000000000%s0%s', h, n)::uuid, c, tests.tr_k(r, 't'), 'R' || n, date '2031-01-01' + 30 * n from generate_series(1, 3) n;
    perform tests.sinv_itax(r, 'bi', (select id from public.taxes where company_id = c order by name_ar limit 1));
    if h = 3 then
      b1 := tests.stk_batch(c, tests.tr_k(r, 't'), 'NEG', '2030-01-01'); b2 := tests.stk_batch(c, tests.tr_k(r, 't'), 'POS', '2030-02-01');
      perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), tests.tr_k(r, 't'), -5, null, b1, 'write_off');
      perform tests.tr_stock(r, 'w', 't', 10, 20, b2);
      perform tests.as_user(tests.tr_k(r, 'user'));
      perform public.company_update_settings(c, '{"allow_negative_stock":false}');
      perform tests.as_postgres();
      for i in 1 .. 3 loop
        begin
          if i < 3 then
            d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 't'), 8, 30, case when i = 2 then jsonb_build_object('batch_id', b2) else '{}'::jsonb end)), jsonb_build_array(tests.sinv_p('cash', 240))));
            v := tests.sinv_post(r, 'user', d);
            w := 'sell ' || (v ->> 'number') || ' of eight, the batches at -5 and 10 ' || (v -> 'warnings')::text;
          else
            d := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(tests.tr_k(r, 't'), tests.tr_k(r, 'piece'), 8, jsonb_build_object('batch_id', b2))));
            v := tests.dd_send(r, 'user', d);
            w := 'transfer of eight, the batches at -5 and 10 ' || (v ->> 'status');
          end if;
        exception when sqlstate 'P0001' then
          get stacked diagnostics m = pg_exception_detail; w := 'refused ' || sqlerrm || ' ' || m;
        end;
        perform tests.as_postgres();
        insert into tests.cmp_log (w) values (h || ' m1.' || i || ' ' || w);
        perform tests.tr_stock(r, 'w', 't', 8, 20, b2);
      end loop;
    end if;
    perform setseed(0.3 * h);
    for i in 1 .. 260 loop
      begin
        w := tests.cmp_step(r);
      exception when sqlstate 'P0001' then
        get stacked diagnostics m = pg_exception_detail; w := 'refused ' || sqlerrm || ' ' || m;
      end;
      perform tests.as_postgres();
      insert into tests.cmp_log (w) values (h || ' ' || i || ' ' || w);
    end loop;
    insert into tests.cmp_log (w) select h || ' company ' || c;
  end loop;
end $$;
create view tests.cmp_co as select n, substr(w, 11)::uuid as id from tests.cmp_log where w like '_ company %';
\pset format unaligned
\pset tuples_only on
select w from tests.cmp_log where w not like '% company %' order by n;
select 'move', i.code, w.code, b.batch_no, trim_scale(m.qty), m.move_type, m.source_type, coalesce(si.number, sr.number, '-'), k.unit_cost_base, k.cost_amount, k.cost_diff_amount, k.rounding_amount, k.avg_cost_before, k.last_cost_before,
       trim_scale(k.neg_qty), trim_scale(k.covered_qty), (select count(*) from public.stock_moves m2 where m2.company_id = m.company_id and (m2.created_at, m2.id) <= (select x.created_at, x.id from public.stock_moves x where x.id = k.reverses_move_id))
  from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id join public.items i on i.id = m.item_id join public.warehouses w on w.id = m.warehouse_id left join public.batches b on b.id = m.batch_id
  left join public.sales_invoices si on si.id = m.source_id left join public.sales_returns sr on sr.id = m.source_id order by (select n from tests.cmp_co o where o.id = m.company_id), m.created_at, m.id;
select 'cost', i.code, k.avg_cost_base, k.last_cost_base, k.stock_value_base from public.item_costs k join public.items i on i.id = k.item_id order by (select n from tests.cmp_co o where o.id = k.company_id), i.code;
select 'balance', i.code, w.code, b.batch_no, s.qty from public.stock_balances s join public.items i on i.id = s.item_id join public.warehouses w on w.id = s.warehouse_id left join public.batches b on b.id = s.batch_id order by (select n from tests.cmp_co o where o.id = s.company_id), 2, 3, 4;
select 'entry', e.number, e.entry_date, e.source_type, e.status, e.description, l.line_no, a.code, l.debit, l.credit, l.currency, l.amount_currency, l.exchange_rate, l.party_type, l.memo
  from public.journal_entries e join public.journal_lines l on l.entry_id = e.id join public.accounts a on a.id = l.account_id order by (select n from tests.cmp_co o where o.id = e.company_id), e.number, l.line_no;
select 'invoice', (to_jsonb(i) - array['delivery_mode'])::text from public.sales_invoices i order by (select n from tests.cmp_co o where o.id = i.company_id), i.number, i.total;
select 'return', (to_jsonb(i) - array['undelivered'])::text from public.sales_returns i order by (select n from tests.cmp_co o where o.id = i.company_id), i.number;
do $$
declare c record; f text; v jsonb;
begin
  for c in select id from tests.cmp_co order by n loop
    perform tests.as_user((select user_id from public.company_members where company_id = c.id and role = 'owner'));
    foreach f in array array['report_stock_balances', 'report_stock_valuation', 'report_low_stock', 'report_negative_stock', 'report_slow_moving', 'report_item_profitability', 'report_trial_balance', 'report_balance_sheet',
                             'report_income_statement', 'report_sales_summary', 'report_stock_slips', 'alerts_counts'] loop
      execute format('select public.%I(%L, %L::jsonb)', f, c.id, case f when 'report_stock_slips' then '{"limit":500}' else '{}' end) into v;
      if f = 'report_stock_slips' then             -- every slip is of one instant here and they come by their ids: by number instead
        v := (select jsonb_agg(e - 'source_id' - 'note' order by e ->> 'number', e ->> 'source_type', e ->> 'direction', e ->> 'warehouse_name', (e ->> 'value')::numeric) from jsonb_array_elements(v -> 'rows') e);
      end if;
      perform tests.as_postgres();
      insert into tests.cmp_log (w) values ('report ' || f || ' ' || v::text);
      perform tests.as_user((select user_id from public.company_members where company_id = c.id and role = 'owner'));
    end loop;
    perform tests.as_postgres();
  end loop;
end $$;
select w from tests.cmp_log where w like 'report %' order by n;
