-- T012: random histories (a fixed seed each, so a failure repeats). After EVERY document the invariants of the design §2.5 are read; whole histories are undone.
--   dlr_01 negative stock refused: purchases, immediate and later sales over two warehouses, an item with batches, deliveries, reversals, rests cancelled, returns,
--          cancelled invoices, counts
--   dlr_02 the same with negative stock allowed
--   dlr_03 whole histories undone (every rest cancelled, everything delivered returned, in a random order): cost of sales is exactly 0 when stock never went
--          below zero, and within cents (the covers of a deficit are priced per unit) when it did. Returns made WHILE stock is below zero are left out of the
--          second: their covers are shared between documents by rule S27, as they were before T012, and need not add up to 0
-- Helpers: deliveries.test.sql.

-- the first invariant that does not hold, or null
create or replace function tests.dlr_broken(r jsonb)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v text;
begin
  perform tests.as_postgres();
  if tests.stk_ledger(c) <> tests.stk_value(c) then return '1141 - 1143 ' || tests.stk_ledger(c) || ' <> the value of the available ' || tests.stk_value(c); end if;
  if - tests.stk_key_balance(c, 'inventory_undelivered') <> (select coalesce(sum(reserved_value), 0) from public.sales_line_reservation_costs where company_id = c) then return '1143 <> the reserved value'; end if;
  select 'value and average of ' || ic.item_id into v from public.item_costs ic
   where ic.company_id = c and ((tests.stk_qty(c, ic.item_id) = 0 and ic.stock_value_base <> 0)
      or (tests.stk_qty(c, ic.item_id) > 0 and abs(ic.stock_value_base - tests.stk_qty(c, ic.item_id) * ic.avg_cost_base) > 0.01)) limit 1;
  if v is not null then return v; end if;
  if exists (select 1 from (select warehouse_id, item_id, batch_id, sum(q) as q from (select warehouse_id, item_id, batch_id, qty as q from public.stock_balances where company_id = c
               union all select warehouse_id, item_id, batch_id, - qty from public.stock_moves where company_id = c) u group by 1, 2, 3) x where q <> 0) then return 'the balances <> the moves'; end if;
  if exists (select 1 from (select warehouse_id, item_id, sum(a) as a, sum(b) as b, sum(k) as k from (
               select warehouse_id, item_id, qty as a, 0 as b, 0 as k from public.stock_reserved where company_id = c
               union all select warehouse_id, item_id, 0, reserved_qty, 0 from public.sales_line_reservations where company_id = c
               union all select warehouse_id, item_id, 0, 0, qty from public.stock_reservation_moves where company_id = c) u group by 1, 2) x where a <> b or a <> k) then return 'the reserved, the lines and the ledger'; end if;
  if exists (select 1 from public.sales_line_reservations s join public.sales_line_reservation_costs k on k.line_id = s.line_id where s.company_id = c and s.reserved_qty = 0 and k.reserved_value <> 0) then return 'a finished line left something on 1143'; end if;
  if exists (select 1 from public.sales_line_reservations s where s.company_id = c and s.delivered_qty <> (
               select coalesce(sum(l.base_qty), 0) from public.delivery_note_lines l join public.delivery_notes n on n.id = l.note_id where l.invoice_line_id = s.line_id and n.status = 'posted')) then return 'the delivered <> the notes'; end if;
  if (select coalesce(sum(debit - credit), 0) from public.journal_lines where company_id = c) <> 0 then return 'the trial balance'; end if;
  return null;
end $$;

create or replace function tests.dlr_pick(p_n int) returns int language sql volatile as $$ select 1 + floor(random() * p_n)::int $$;

-- one random document of the first p_kinds: 13 = purchases, sales, deliveries and their reversals; 17 = and rests and returns; 20 = and cancels and counts. The word for it, with '!' when the application refused it. Any other error is the test's failure.
create or replace function tests.dlr_step(r jsonb, p_kinds int)
returns text language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); k int := tests.dlr_pick(p_kinds); it text := (array['x', 'x', 'y'])[tests.dlr_pick(3)]; wh text := (array['w', 'w', 'w2'])[tests.dlr_pick(3)];
  what text; v uuid; l record; q numeric; b uuid; z text := random()::text;      -- picks by number, not by id: the same history every time
begin
  begin
    if k <= 4 then
      what := 'buy';
      if it = 'y' then b := (select id from public.batches where company_id = c and item_id = tests.tr_k(r, 'y') order by md5(z || batch_no) limit 1); end if;
      perform tests.tr_stock(r, wh, it, tests.dlr_pick(12), round((7 + random() * 30)::numeric, 4), b);
    elsif k <= 6 then
      what := 'sell';
      perform tests.dld_sell(r, jsonb_build_array(jsonb_build_array(it, tests.dlr_pick(9), 50, jsonb_build_object('warehouse_id', r ->> wh)), jsonb_build_array('x', tests.dlr_pick(4), 50)), '{"delivery_mode":"immediate"}');
    elsif k <= 9 then
      what := 'later';
      perform tests.dld_sell(r, jsonb_build_array(jsonb_build_array(it, tests.dlr_pick(9), 50, jsonb_build_object('warehouse_id', r ->> wh)), jsonb_build_array('x', tests.dlr_pick(7), 50)));
    elsif k <= 12 then
      what := 'deliver';
      select s.*, i.line_no into l from public.sales_line_reservations s join public.sales_invoice_lines i on i.id = s.line_id join public.sales_invoices d on d.id = i.invoice_id
       where s.company_id = c and s.reserved_qty > 0 order by md5(z || d.number || i.line_no) limit 1;
      if not found then return what || '-'; end if;
      perform tests.dld_note(r, 'user', tests.dld_pl(r, l.invoice_id, jsonb_build_array(jsonb_build_array(l.line_no, trim_scale(least(l.reserved_qty, tests.dlr_pick(5))))), jsonb_build_object('warehouse_id', l.warehouse_id)));
    elsif k = 13 then
      what := 'reverse';
      select n.id into v from public.delivery_notes n where n.company_id = c and n.status = 'posted' and n.kind = 'later' order by md5(z || n.number) limit 1;
      if v is null then return what || '-'; end if;
      perform tests.dld_rev(r, 'user', v);
    elsif k = 14 then
      what := 'rest';
      select s.*, i.line_no into l from public.sales_line_reservations s join public.sales_invoice_lines i on i.id = s.line_id join public.sales_invoices d on d.id = i.invoice_id
       where s.company_id = c and s.reserved_qty > 0 order by md5(z || d.number || i.line_no) limit 1;
      if not found then return what || '-'; end if;
      perform tests.dld_ret(r, l.invoice_id, jsonb_build_array(jsonb_build_array(l.line_no, trim_scale(least(l.reserved_qty, tests.dlr_pick(6))), 50)), true);
    elsif k <= 17 then
      what := 'return';
      select i.id, i.line_no, i.invoice_id, coalesce(s.delivered_qty + s.cancelled_qty, i.base_qty) - coalesce((select sum(x.base_qty) from public.sales_return_lines x where x.original_line_id = i.id), 0) as can into l
        from public.sales_invoice_lines i join public.sales_invoices d on d.id = i.invoice_id left join public.sales_line_reservations s on s.line_id = i.id
       where i.company_id = c and d.status = 'posted' and d.customer_id = tests.tr_k(r, 'cc') order by md5(z || d.number || i.line_no) limit 1;
      if not found or l.can <= 0 then return what || '-'; end if;
      perform tests.dld_ret(r, l.invoice_id, jsonb_build_array(jsonb_build_array(l.line_no, trim_scale(least(l.can, tests.dlr_pick(6))), 50)));
    elsif k = 18 then
      what := 'cancel';
      select id into v from public.sales_invoices where company_id = c and status = 'posted' order by md5(z || number) limit 1;
      if v is null then return what || '-'; end if;
      perform tests.sinv_cancel(r, 'user', v);
    else
      what := 'count';
      if it = 'y' then b := (select id from public.batches where company_id = c and item_id = tests.tr_k(r, 'y') order by md5(z || batch_no) limit 1); end if;
      q := case when random() < 0.6 then - tests.dlr_pick(4) else tests.dlr_pick(3) end;
      perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, wh), tests.tr_k(r, it), q, null, b, 'count_adjust');
    end if;
  exception when sqlstate 'P0001' then
    if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE') then raise; end if;
    perform tests.as_postgres();
    return what || '!';
  end;
  perform tests.as_postgres();
  return what;
end $$;

create or replace function tests.dlr_new(p_email text, p_negative boolean)
returns jsonb language plpgsql as $$
declare r jsonb := tests.dld_new(p_email, p_negative); c uuid := tests.tr_k(r, 'company');
begin
  update public.customers set credit_limit = 100000000 where id = tests.tr_k(r, 'cc');
  insert into public.batches (company_id, item_id, batch_no, expiry_date) select c, tests.tr_k(r, 'y'), 'R' || n, tests.dd_today() + 30 * n from generate_series(1, 3) n;
  return tests.dld_base(r);
end $$;

create or replace function tests.dlr_run(r jsonb, p_seed double precision, p_steps int, p_kinds int)
returns text language plpgsql as $$
declare i int; w text; b text; done text[] := '{}';
begin
  perform setseed(p_seed);
  for i in 1 .. p_steps loop
    w := tests.dlr_step(r, p_kinds);
    done := done || w;
    b := tests.dlr_broken(r);
    if b is not null then return format('step %s (%s): %s', i, w, b); end if;
  end loop;
  -- every kind of document was really made
  return (select string_agg(k, ',' order by k) from (select distinct d as k from unnest(done) d where d !~ '[-!]$') x);
end $$;

create or replace function tests.test_dlr_01_strict()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dlr_new('dlr1@x.test', false);
begin
  return next is(tests.dlr_run(r, 0.21, 130, 20), 'buy,cancel,count,deliver,later,rest,return,reverse,sell', 'the invariants after each of 130 documents, negative stock refused');
end $t$;
create or replace function tests.test_dlr_02_negative()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dlr_new('dlr2@x.test', true);
begin
  return next is(tests.dlr_run(r, 0.34, 130, 20), 'buy,cancel,count,deliver,later,rest,return,reverse,sell', 'the invariants after each of 130 documents, negative stock allowed');
end $t$;

-- all that is left of every invoice: the rest cancelled, the delivered returned
create or replace function tests.dlr_undo_all(r jsonb)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); l record; z text := random()::text;
begin
  for l in select s.*, i.line_no from public.sales_line_reservations s join public.sales_invoice_lines i on i.id = s.line_id join public.sales_invoices d on d.id = i.invoice_id
            where s.company_id = c and s.reserved_qty > 0 order by md5(z || d.number || i.line_no) loop
    perform tests.dld_ret(r, l.invoice_id, jsonb_build_array(jsonb_build_array(l.line_no, trim_scale(l.reserved_qty), 50)), true);
  end loop;
  for l in select i.line_no, i.invoice_id, i.base_qty - coalesce((select sum(x.base_qty) from public.sales_return_lines x where x.original_line_id = i.id), 0) as can
             from public.sales_invoice_lines i join public.sales_invoices d on d.id = i.invoice_id where i.company_id = c and d.status = 'posted' and d.customer_id = tests.tr_k(r, 'cc') order by md5(z || d.number || i.line_no) loop
    continue when l.can <= 0;
    perform tests.dld_ret(r, l.invoice_id, jsonb_build_array(jsonb_build_array(l.line_no, trim_scale(l.can), 50)));
  end loop;
end $$;

create or replace function tests.test_dlr_03_undone()
returns setof text language plpgsql as $t$
declare r jsonb; i int; j int; b uuid; wh text; e text; v_kinds text;
begin
  for i in 1 .. 6 loop
    r := tests.dlr_new('dlr3' || i || '@x.test', i > 3);
    v_kinds := tests.dlr_run(r, 0.1 * i, 45, case when i > 3 then 13 else 17 end);
    if i > 3 then                                                   -- receipts that cover every deficit
      foreach wh in array array['w', 'w2'] loop
        perform tests.tr_stock(r, wh, 'x', 300, 25);
        for b in select id from public.batches where company_id = tests.tr_k(r, 'company') order by batch_no loop perform tests.tr_stock(r, wh, 'y', 200, 25, b); end loop;
      end loop;
    end if;
    perform tests.dlr_undo_all(r);
    e := tests.dlr_broken(r);
    return next is(e, null, format('history %s (%s): the invariants', i, v_kinds));
    return next is(tests.stk_key_balance(tests.tr_k(r, 'company'), 'inventory_undelivered'), 0::numeric, format('history %s: nothing on 1143', i));
    return next ok(abs(tests.stk_key_balance(tests.tr_k(r, 'company'), 'cogs') - (r ->> 'c0')::numeric) <= case when i > 3 then 0.05 else 0 end,
      format('history %s: cost of sales left %s', i, tests.stk_key_balance(tests.tr_k(r, 'company'), 'cogs') - (r ->> 'c0')::numeric));
  end loop;
end $t$;
