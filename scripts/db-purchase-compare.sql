-- T013: what immediate purchase invoices write and what the reports say of them, as text without ids and clocks, so that two databases can be compared:
-- scripts/db-immediate-compare.sh runs it (COMPARE_SQL=db-purchase-compare.sql COMPARE_GROUP=purchases_returns) on a database before T013 and on one with it.
-- 300 purchases by a fixed seed, 100 in each of three companies, through the RPCs: in pounds and in dollars (at the day's rate and at another), one to four lines, the
-- same item twice, cartons, batches (known and new), a discount, a tax of each kind, carriage paid from the box or by the supplier, against orders, paid at once, in part
-- or on credit, of today and of days before, some saved twice; and between them sales, returns (with and without a warehouse), price credits, cancels, payments,
-- transfers and write-offs; with negative stock allowed (1), refused (2), allowed with stock below zero from the start (3).
-- After them 180 chains, 60 in each company: one purchase of two or three lines, half of them in dollars, and its returns and price credits in one of six orders, until all of it
-- is back. The random steps hold no return after a credit of the same purchase, so a fault in how a credit is netted into the returns after it passed them unseen.
-- Last, in each company, eight cases that neither meets (cmp_edges).
-- No line names a warehouse: that is the only way to buy before T013, and after it the way of every page but the full form of a company with several warehouses.
-- Needs the test helpers of the group purchases_returns. Everything is rolled back. The papers T013 gives such an invoice are checked here, not printed: they are the one
-- difference there may be.
create table tests.cmp_log (n serial, w text);
create or replace function tests.cmp_pick(p int) returns int language sql volatile as $$ select 1 + floor(random() * p)::int $$;
create or replace function tests.cmp_line(r jsonb, p_new_batch text)
returns jsonb language plpgsql as $$
declare it text := (array['a', 'a', 'bi', 'bi', 'ci', 't'])[tests.cmp_pick(6)]; b int := tests.cmp_pick(3); x jsonb := '{}'; q numeric := tests.cmp_pick(12); p numeric := round((5 + random() * 60)::numeric, tests.cmp_pick(5) - 1);
begin
  if random() < 0.35 then x := x || jsonb_build_object('discount', round((random() * 0.3)::numeric, 4)::text); end if;
  if random() < 0.4 then x := x || jsonb_build_object('tax_id', r -> (case when random() < 0.5 then 'tax_on' else 'tax_in' end)); end if;
  if it = 'bi' and random() < 0.5 then x := x || jsonb_build_object('unit_id', r ->> 'carton'); q := tests.cmp_pick(4); p := round(p * 12, 2); end if;
  if it = 't' then
    x := x || case when p_new_batch is not null and random() < 0.4 then jsonb_build_object('batch_no', p_new_batch, 'expiry_date', '2032-02-02') else jsonb_build_object('batch_no', 'R' || b, 'expiry_date', (date '2031-01-01' + 30 * b)::text) end;
  end if;
  return tests.prt_il(tests.tr_k(r, it), q, p, x);
end $$;
create or replace function tests.cmp_buy(r jsonb, i int)
returns text language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); z text := random()::text; sup text := case when random() < 0.7 then 's1' else 's2' end; ls jsonb := '[]'; x jsonb := '{}'; o record; n int := tests.cmp_pick(4); v jsonb; d jsonb; w text; t numeric; usd boolean := sup = 's2'; k int;
begin
  for k in 1 .. n loop ls := ls || tests.cmp_line(r, case when k = 1 then 'N' || i end); end loop;
  if random() < 0.2 then
    select l.id, l.item_id, l.unit_id, l.unit_cost, l.qty - l.received_qty as left_, p.id as oid into o from public.purchase_order_lines l join public.purchase_orders p on p.id = l.order_id
     where p.company_id = c and p.supplier_id = tests.tr_k(r, sup) and p.status in ('sent', 'partly_received') and l.received_qty < l.qty order by md5(z || p.number || l.line_no) limit 1;
    if found then
      ls := ls || tests.prt_il(o.item_id, greatest(1, tests.cmp_pick(ceil(o.left_)::int + 1)), 11.25, jsonb_build_object('unit_id', o.unit_id, 'order_line_id', o.id));
      x := x || jsonb_build_object('order_id', o.oid);
    end if;
  end if;
  if random() < 0.35 then x := x || jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', round((random() * 300 + 0.01)::numeric, 2), 'paid_by', (array['cash', 'supplier'])[tests.cmp_pick(2)])) ||
      case when random() < 0.4 then jsonb_build_array(jsonb_build_object('amount', 0.05, 'paid_by', 'supplier', 'description', 'نقل')) else '[]'::jsonb end); end if;
  if random() < 0.3 then x := x || jsonb_build_object('invoice_date', tests.dd_today() - tests.cmp_pick(6)); end if;
  if usd and random() < 0.4 then x := x || jsonb_build_object('exchange_rate', (2500 + tests.cmp_pick(200))::numeric + 0.55); end if;
  if random() < 0.3 then x := x || jsonb_build_object('supplier_invoice_no', 'S-' || i); end if;
  w := (array['w', 'w', 'w2'])[tests.cmp_pick(3)];
  x := jsonb_build_object('warehouse_id', r ->> w, 'supplier_id', r ->> sup, 'lines', ls) || x;
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := public.purchase_invoice_save_draft(c, x); t := (d ->> 'total')::numeric;
  k := tests.cmp_pick(4);
  if k <= 2 or random() < 0.2 then           -- saved again: paid now, whole or in part, and the lines the other way round
    x := x || jsonb_build_object('id', d ->> 'id', 'lines', (select jsonb_agg(e order by q desc) from jsonb_array_elements(ls) with ordinality y(e, q)));
    if k <= 2 then x := x || jsonb_build_object('payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', case when k = 1 then t else round(t / 3, 2) end))); end if;
    d := public.purchase_invoice_save_draft(c, x);
  end if;
  v := public.purchase_invoice_post(c, (d ->> 'id')::uuid, gen_random_uuid());
  return 'buy ' || (d - 'updated_at')::text || E'\n  post ' || v::text;
end $$;
create or replace function tests.cmp_step(r jsonb, i int)
returns text language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); k int := tests.cmp_pick(20); z text := random()::text; l record; v jsonb; d uuid; ls jsonb; q numeric; x jsonb := '{}'; it text := (array['a', 'bi', 'ci'])[tests.cmp_pick(3)]; w text := (array['w', 'w2'])[tests.cmp_pick(2)]; sup text := (array['s1', 's2'])[tests.cmp_pick(2)];
begin
  if k <= 10 then return tests.cmp_buy(r, i); end if;
  perform tests.as_user(tests.tr_k(r, 'user'));
  if k = 11 then
    v := public.purchase_order_save(c, jsonb_build_object('warehouse_id', r ->> w, 'supplier_id', r ->> sup, 'status', 'sent', 'lines', jsonb_build_array(tests.po_l(tests.tr_k(r, it), tests.cmp_pick(9)), tests.po_l(tests.tr_k(r, 'bi'), tests.cmp_pick(3), jsonb_build_object('unit_id', r ->> 'carton')))));
    return 'order ' || (v ->> 'number');
  elsif k <= 14 then
    q := tests.cmp_pick(14);
    d := (public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> w, 'lines', jsonb_build_array(tests.sinv_l(tests.tr_k(r, it), q, 90)), 'payments', jsonb_build_array(tests.sinv_p('cash', q * 90)))) ->> 'id')::uuid;
    v := tests.sinv_post(r, 'user', d);
    return 'sell ' || (v ->> 'number') || ' ' || (v -> 'warnings')::text;
  elsif k <= 16 then
    select i.id, i.number, i.status, i.warehouse_id into l from public.purchase_invoices i where i.company_id = c and i.status = 'posted' order by md5(z || i.number) limit 1;
    if not found then return '-'; end if;
    ls := (select jsonb_agg(jsonb_build_object('original_line_id', y.id, 'qty', y.q) order by y.line_no) from (select p.id, p.line_no, least(tests.cmp_pick(3), p.qty) as q from public.purchase_invoice_lines p where p.invoice_id = l.id order by md5(z || p.line_no) limit tests.cmp_pick(2)) y);
    if random() < 0.3 then x := jsonb_build_object('warehouse_id', r ->> w); end if;
    return 'return ' || l.number || ' ' || public.purchase_return_post(c, jsonb_build_object('invoice_id', l.id, 'lines', ls) || x, gen_random_uuid())::text;
  elsif k = 17 then
    select i.id, i.number into l from public.purchase_invoices i where i.company_id = c and i.status = 'posted' order by md5(z || i.number) limit 1;
    if not found then return '-'; end if;
    return 'credit ' || l.number || ' ' || public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', l.id, 'amount', round((random() * 40 + 0.01)::numeric, 2)) || case when random() < 0.4 then jsonb_build_object('tax_id', r ->> 'tax_on') else '{}'::jsonb end, gen_random_uuid())::text;
  elsif k = 18 then
    select i.id, i.number into l from public.purchase_invoices i where i.company_id = c and i.status = 'posted' order by i.posted_at desc, md5(z || i.number) limit 1;
    if not found then return '-'; end if;
    return 'cancel ' || l.number || ' ' || public.purchase_invoice_cancel(c, l.id, 'سبب ' || i)::text;
  elsif k = 19 then
    -- it names its purchase: left to itself it takes the oldest, and of two of one day the one with the lower id
    select i.id, i.number, i.balance_due, i.currency into l from public.purchase_invoices i where i.company_id = c and i.status = 'posted' and i.balance_due > 0 order by md5(z || i.number) limit 1;
    if not found then return '-'; end if;
    q := least(l.balance_due, tests.cmp_pick(300)); sup := case l.currency when 'SDG' then 's1' else 's2' end;
    return 'pay ' || l.number || ' ' || public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', r ->> sup, 'cash_account_id', r ->> (case sup when 's1' then 'box' else 'usdbox' end), 'amount', q,
      'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', l.id, 'amount', q))))::text;
  else
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, w), tests.tr_k(r, it), - tests.cmp_pick(6), null, null, 'write_off'); return 'write off';
  end if;
end $$;
-- one chain: c = a credit without tax, t = with tax, b = of 93 % of what is left, r = one or two of each line back, e = all the rest back; at the end one more credit of 1.00
create or replace function tests.cmp_chain(r jsonb, i int, p_chain text)
returns setof text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); usd boolean := i % 2 = 0; ls jsonb := '[]'; g int; d jsonb; inv uuid; tot numeric; k text; p jsonb; left_ numeric; m text;
begin
  for g in 1 .. 1 + tests.cmp_pick(2) loop
    ls := ls || tests.prt_il(tests.tr_k(r, (array['a', 'bi', 'ci'])[g]), 5 + tests.cmp_pick(5), round((3 + random() * 60)::numeric, tests.cmp_pick(5) - 1),
           jsonb_build_object('discount', (array['0', '0.1', '0.0725'])[tests.cmp_pick(3)]) || (array[jsonb_build_object('tax_id', r -> 'tax_on'), jsonb_build_object('tax_id', r -> 'tax_in'), '{}'::jsonb])[tests.cmp_pick(3)]);
  end loop;
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> (case when usd then 's2' else 's1' end), 'lines', ls) || case when usd then '{"exchange_rate": 2500.55}'::jsonb else '{}'::jsonb end);
  inv := (d ->> 'id')::uuid; tot := (d ->> 'total')::numeric;
  return next 'buy ' || public.purchase_invoice_post(c, inv, gen_random_uuid())::text;
  foreach k in array string_to_array(p_chain, ' ') loop
    left_ := tot - (select coalesce(sum(x.total), 0) from public.purchase_returns x where x.original_invoice_id = inv);
    if k in ('r', 'e') then
      p := jsonb_build_object('lines', (select jsonb_agg(jsonb_build_object('original_line_id', l.id, 'qty', case k when 'e' then q.rest else least(q.rest, tests.cmp_pick(2)) end) order by l.line_no)
             from public.purchase_invoice_lines l cross join lateral (select l.qty - coalesce((select sum(y.qty) from public.purchase_return_lines y where y.original_line_id = l.id), 0) as rest) q where l.invoice_id = inv and q.rest > 0));
    else
      p := jsonb_build_object('kind', 'price_credit', 'amount', case k when 'b' then round(left_ * 0.93, 2) else greatest(round(tot * (0.02 + random() * 0.13)::numeric, 2), 0.01) end) || case k when 't' then jsonb_build_object('tax_id', r ->> 'tax_on') else '{}'::jsonb end;
    end if;
    return next k || ' ' || public.purchase_return_post(c, jsonb_build_object('invoice_id', inv) || p, gen_random_uuid())::text;
  end loop;
  begin
    return next 'one more: ' || public.purchase_return_post(c, jsonb_build_object('invoice_id', inv, 'kind', 'price_credit', 'amount', 1), gen_random_uuid())::text;
  exception when sqlstate 'P0001' then get stacked diagnostics m = pg_exception_detail; return next 'one more: ' || sqlerrm || ' ' || m;
  end;
end $$;
-- eight cases the chains and the random steps do not meet, each on an item of its own: what is refused (a line twice, another batch, a day before the invoice), and what a credit or a cancel does to goods
-- sold, sold and not delivered, or gone; and a tax with an account of its own
create or replace function tests.cmp_edges(r jsonb)
returns setof text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); it uuid[]; un uuid; own uuid; tx uuid; inv uuid; two uuid; l uuid; b uuid; k int; what text; q jsonb; v jsonb; m text; f jsonb;
begin
  select base_unit_id into un from public.items where id = tests.tr_k(r, 'a');
  perform tests.as_user(tests.tr_k(r, 'user'));
  for k in 1 .. 4 loop
    it := it || (public.item_upsert(c, jsonb_build_object('code', 'Z' || k, 'name_ar', 'حالة ' || k, 'kind', 'stock', 'base_unit_id', un, 'price_currency', 'SDG', 'track_batches', false, 'units', jsonb_build_array(jsonb_build_object('unit_id', un, 'factor', 1)))) ->> 'id')::uuid;
  end loop;
  own := (public.account_upsert(c, jsonb_build_object('code', '1158', 'name_ar', 'ضريبة خاصة', 'type', 'asset', 'parent_id', (select id from public.accounts where company_id = c and code = '115'))) ->> 'id')::uuid;
  tx := (public.tax_upsert(c, jsonb_build_object('name_ar', 'ض خاصة', 'rate', 10, 'is_inclusive', false, 'account_in', own)) ->> 'id')::uuid;
  create temp table if not exists cmp_e (what text, f jsonb); delete from cmp_e;
  -- 1. the tax's own account: a return and a credit
  inv := tests.cmp_get(r, jsonb_build_array(tests.prt_il(it[1], 10, 20, jsonb_build_object('tax_id', tx)))); l := (select id from public.purchase_invoice_lines where invoice_id = inv);
  insert into cmp_e values ('own tax, return', jsonb_build_object('invoice_id', inv, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l, 'qty', 2)))),
    ('own tax, credit', jsonb_build_object('invoice_id', inv, 'kind', 'price_credit', 'amount', 30, 'tax_id', tx)),
  -- 2. and 3. a line twice; a day before the invoice
    ('a line twice', jsonb_build_object('invoice_id', inv, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l, 'qty', 1), jsonb_build_object('original_line_id', l, 'qty', 1)))),
    ('before the invoice', jsonb_build_object('invoice_id', inv, 'return_date', tests.dd_today() - 1, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', l, 'qty', 1))));
  -- 4. another batch than the invoice's, though it is in stock
  two := tests.cmp_get(r, jsonb_build_array(tests.prt_il(tests.tr_k(r, 't'), 5, 9, '{"batch_no": "R1", "expiry_date": "2031-01-31"}'))); inv := tests.cmp_get(r, jsonb_build_array(tests.prt_il(tests.tr_k(r, 't'), 5, 9, '{"batch_no": "R2", "expiry_date": "2031-03-02"}')));
  select id into b from public.batches where company_id = c and item_id = tests.tr_k(r, 't') and batch_no = 'R1';
  insert into cmp_e values ('another batch', jsonb_build_object('invoice_id', inv, 'lines', (select jsonb_agg(jsonb_build_object('original_line_id', x.id, 'batch_id', b, 'qty', 1)) from public.purchase_invoice_lines x where x.invoice_id = inv)));
  -- 5. a credit when 7 of 10 are sold
  inv := tests.cmp_get(r, jsonb_build_array(tests.prt_il(it[2], 10, 20))); perform tests.cmp_sold(r, it[2], 7, '{}');
  insert into cmp_e values ('part of it sold, credit', jsonb_build_object('invoice_id', inv, 'kind', 'price_credit', 'amount', 50));
  -- 6. a credit when 4 of 10 are sold and not delivered
  inv := tests.cmp_get(r, jsonb_build_array(tests.prt_il(it[3], 10, 20))); perform tests.cmp_sold(r, it[3], 4, '{"delivery_mode": "later"}');
  insert into cmp_e values ('sold, not delivered, credit', jsonb_build_object('invoice_id', inv, 'kind', 'price_credit', 'amount', 50));
  for what, f in select e.what, e.f from cmp_e e order by e.ctid loop
    begin
      perform tests.as_user(tests.tr_k(r, 'user')); v := public.purchase_return_post(c, f, gen_random_uuid()); return next what || ': ' || v::text;
    exception when sqlstate 'P0001' then get stacked diagnostics m = pg_exception_detail; return next what || ': ' || sqlerrm || ' ' || m; end;
  end loop;
  -- 7. a dear purchase cancelled when what is left is worth less than it: the shortfall is booked
  inv := tests.cmp_get(r, jsonb_build_array(tests.prt_il(it[4], 5, 10))); two := tests.cmp_get(r, jsonb_build_array(tests.prt_il(it[4], 5, 100))); perform tests.cmp_sold(r, it[4], 5, '{}');
  perform tests.as_user(tests.tr_k(r, 'user')); return next 'worth more than what is left, cancelled: ' || public.purchase_invoice_cancel(c, two, 'سُجّلت مرتين')::text;
end $$;
create or replace function tests.cmp_get(r jsonb, p_lines jsonb)
returns uuid language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); d uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', p_lines)) ->> 'id')::uuid; perform public.purchase_invoice_post(c, d, gen_random_uuid());
  perform tests.as_postgres(); return d;
end $$;
create or replace function tests.cmp_sold(r jsonb, p_item uuid, p_qty numeric, p_extra jsonb)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company');
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_invoice_post(c, (public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'lines', jsonb_build_array(tests.sinv_l(p_item, p_qty, 90)), 'payments', jsonb_build_array(tests.sinv_p('cash', p_qty * 90))) || p_extra) ->> 'id')::uuid);
  perform tests.as_postgres();
end $$;
do $$
declare r jsonb; i int; h int; w text; c uuid; m text; n int; v_said text[];
begin
  for h in 1 .. 3 loop
    -- moves go by the ids of the items: the fixture again until the ids are in the order of the codes, so both databases post in one order
    loop
      begin
        r := tests.po_new('cmp' || h || '@x.test');
        exit when (r ->> 'a') < (r ->> 'bi') and (r ->> 'bi') < (r ->> 'ci') and (r ->> 'ci') < (r ->> 't');
        raise exception using errcode = 'MZ002', message = 'again';
      exception when sqlstate 'MZ002' then null;
      end;
    end loop;
    c := tests.tr_k(r, 'company');
    perform tests.dd_cover(c, tests.dd_today() - 10);
    perform tests.stk_neg_off(c, (h <> 2)::text);
    -- batches by fixed ids: a cancel gives batches back in the order of their ids
    insert into public.batches (id, company_id, item_id, batch_no, expiry_date) select format('00000000-0000-4000-8000-000000000%s0%s', h, g)::uuid, c, tests.tr_k(r, 't'), 'R' || g, date '2031-01-01' + 30 * g from generate_series(1, 3) g;
    perform tests.as_user(tests.tr_k(r, 'user'));
    r := r || jsonb_build_object('tax_on', public.tax_upsert(c, '{"name_ar": "ضريبة فوق السعر", "rate": 17, "is_inclusive": false}') ->> 'id', 'tax_in', public.tax_upsert(c, '{"name_ar": "ضريبة داخل السعر", "rate": 15, "is_inclusive": true}') ->> 'id');
    perform tests.as_postgres();
    update public.items set min_stock = 30 where company_id = c and code in ('A1', 'B1');
    if h = 3 then perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), tests.tr_k(r, 'ci'), -40, null, null, 'write_off'); end if;
    perform setseed(0.29 * h);
    i := 0; n := 0;
    while n < 100 and i < 900 loop
      i := i + 1;
      begin
        w := tests.cmp_step(r, i);
        if w like 'buy %' then n := n + 1; end if;
      exception when sqlstate 'P0001' then
        get stacked diagnostics m = pg_exception_detail; w := 'refused ' || sqlerrm || ' ' || regexp_replace(m, '"line": \d+, "reason": "consumed"', '"reason": "consumed"');   -- of two lines of one item: the one with the lower id
      end;
      perform tests.as_postgres();
      -- everything here is of one instant; a payment goes to the older of two purchases of one day, and that must not be decided by their ids
      update public.purchase_invoices set posted_at = posted_at + make_interval(secs => i), created_at = created_at + make_interval(secs => i) where company_id = c and posted_at = now();
      insert into tests.cmp_log (w) values (h || ' ' || i || ' ' || w);
    end loop;
    perform setseed(0.31 * h);
    for i in 1 .. 60 loop
      m := (array['c r r e', 'r c r e', 't r c r e', 'c t r r e', 'b r r e', 'r t r c e'])[1 + (i - 1) / 2 % 6];
      v_said := array(select x from tests.cmp_chain(r, i, m) x);
      perform tests.as_postgres();
      insert into tests.cmp_log (w) select h || ' chain ' || i || ' (' || m || ') ' || x from unnest(v_said) with ordinality q(x, o) order by o;
      update public.purchase_invoices set posted_at = posted_at + make_interval(secs => 1000 + i), created_at = created_at + make_interval(secs => 1000 + i) where company_id = c and posted_at = now();
    end loop;
    v_said := array(select x from tests.cmp_edges(r) x);
    perform tests.as_postgres();
    insert into tests.cmp_log (w) select h || ' edge ' || x from unnest(v_said) with ordinality q(x, o) order by o;
    insert into tests.cmp_log (w) select h || ' company ' || c;
  end loop;
end $$;
create view tests.cmp_co as select n, substr(w, 11)::uuid as id from tests.cmp_log where w like '_ company %';
\pset format unaligned
\pset tuples_only on
select w from tests.cmp_log where w not like '% company %' order by n;
select 'move', i.code, w.code, b.batch_no, trim_scale(m.qty), m.move_type, m.source_type, coalesce(pi.number, pr.number, si.number, '-'), m.move_date, k.unit_cost_base, k.cost_amount, k.cost_diff_amount, k.rounding_amount, k.avg_cost_before, k.last_cost_before,
       trim_scale(k.neg_qty), trim_scale(k.covered_qty)
  from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id join public.items i on i.id = m.item_id join public.warehouses w on w.id = m.warehouse_id left join public.batches b on b.id = m.batch_id
  left join public.purchase_invoices pi on pi.id = m.source_id left join public.purchase_returns pr on pr.id = m.source_id left join public.sales_invoices si on si.id = m.source_id order by (select n from tests.cmp_co o where o.id = m.company_id), m.created_at, m.id;
select 'cost', i.code, k.avg_cost_base, k.last_cost_base, k.stock_value_base from public.item_costs k join public.items i on i.id = k.item_id order by (select n from tests.cmp_co o where o.id = k.company_id), i.code;
select 'balance', i.code, w.code, b.batch_no, s.qty from public.stock_balances s join public.items i on i.id = s.item_id join public.warehouses w on w.id = s.warehouse_id left join public.batches b on b.id = s.batch_id order by (select n from tests.cmp_co o where o.id = s.company_id), 2, 3, 4;
select 'entry', e.number, e.entry_date, e.source_type, e.status, e.description, l.line_no, a.code, l.debit, l.credit, l.currency, l.amount_currency, l.exchange_rate, l.party_type, l.memo
  from public.journal_entries e join public.journal_lines l on l.entry_id = e.id join public.accounts a on a.id = l.account_id order by (select n from tests.cmp_co o where o.id = e.company_id), e.number, l.line_no;
-- the columns T013 added say «immediate» and nothing else (checked at the end), so they are not printed
-- and PR 4a's four say «not an import invoice»
select 'invoice', (to_jsonb(i) - 'receipt_mode' - 'expected_arrival_date' - 'transit_account_id' - 'is_import' - 'incoterm' - 'bill_of_lading' - 'customs_declaration_no')::text from public.purchase_invoices i order by (select n from tests.cmp_co o where o.id = i.company_id), i.number, i.total, i.created_at;
select 'line', (to_jsonb(l) - 'warehouse_id')::text from public.purchase_invoice_lines l join public.purchase_invoices i on i.id = l.invoice_id order by (select n from tests.cmp_co o where o.id = l.company_id), i.number, i.total, l.line_no;
-- the columns of an accepted claim are 0 or empty here (checked at the end), so they are not printed
select 'returned', (to_jsonb(i) - 'claim_settlement_id' - 'freight_amount' - 'reversal_entry_id' - 'cancelled_at' - 'cancelled_by' - 'cancel_reason' - 'cancel_request_id')::text from public.purchase_returns i order by (select n from tests.cmp_co o where o.id = i.company_id), i.number;
select 'returned line', to_jsonb(l)::text from public.purchase_return_lines l join public.purchase_returns i on i.id = l.return_id order by (select n from tests.cmp_co o where o.id = l.company_id), i.number, l.line_no;
select 'order line', o.number, o.status, l.line_no, l.received_qty from public.purchase_order_lines l join public.purchase_orders o on o.id = l.order_id order by (select n from tests.cmp_co c where c.id = l.company_id), o.number, l.line_no;
select 'settled', v.number, a.document_type, coalesce(pi.number, '-'), a.amount from public.voucher_allocations a join public.vouchers v on v.id = a.voucher_id left join public.purchase_invoices pi on pi.id = a.document_id order by (select n from tests.cmp_co c where c.id = a.company_id), v.number, 3, 4, a.amount;
select 'sequence', s.doc_type, s.prefix, s.next_value from public.document_sequences s where s.doc_type <> 'grn' order by (select n from tests.cmp_co c where c.id = s.company_id), s.doc_type, s.next_value;
select 'audit', l.table_name, l.action, count(*) from audit.log l where l.company_id in (select id from tests.cmp_co) and l.table_name not in ('receipt_notes', 'receipt_note_lines') and coalesce(l.new_data ->> 'doc_type', '') <> 'grn'
   and coalesce(l.new_data ->> 'system_key', l.new_data ->> 'key', '') not in ('purchases_in_transit', 'supplier_claims')      -- a new company's chart has T013's accounts
   and not (l.table_name = 'accounts' and l.action = 'insert' and l.new_data ->> 'code' ~ '^512[0-9]?$')      -- and the group of import expenses with its ten
 group by 2, 3, l.company_id order by (select n from tests.cmp_co c where c.id = l.company_id), 2, 3;
do $$
declare c record; f text; v jsonb;
begin
  for c in select id from tests.cmp_co order by n loop
    foreach f in array array['report_stock_balances', 'report_stock_valuation', 'report_low_stock', 'report_negative_stock', 'report_slow_moving', 'report_item_profitability', 'report_trial_balance', 'report_balance_sheet',
                             'report_income_statement', 'report_purchases_summary', 'report_ap_aging', 'report_tax', 'report_stock_slips', 'alerts_counts'] loop
      perform tests.as_user((select user_id from public.company_members where company_id = c.id and role = 'owner'));
      execute format('select public.%I(%L, %L::jsonb)', f, c.id, case f when 'report_stock_slips' then '{"limit":500}' else '{}' end) into v;
      if f = 'report_stock_slips' then             -- every slip is of one instant here and they come by their ids: by number instead
        v := (select jsonb_agg(e - 'source_id' - 'note' order by e ->> 'number', e ->> 'source_type', e ->> 'direction', e ->> 'warehouse_name', (e ->> 'value')::numeric) from jsonb_array_elements(v -> 'rows') e);
      end if;
      perform tests.as_postgres();
      insert into tests.cmp_log (w) values ('report ' || f || ' ' || v::text);
    end loop;
  end loop;
end $$;
select w from tests.cmp_log where w like 'report %' order by n;
-- with T013: every posted purchase has one paper in its one warehouse, with all its lines, in force or reversed as the invoice is, and nothing else hangs on the papers
do $$
declare bad int; n int;
begin
  select count(*) into bad from public.purchase_invoices i where coalesce(to_jsonb(i) ->> 'receipt_mode', 'immediate') <> 'immediate' or to_jsonb(i) ->> 'transit_account_id' is not null;
  if bad > 0 then raise exception 'cmp: % purchases are not immediate', bad; end if;
  select count(*) into bad from (select to_jsonb(i) as j from public.purchase_invoices i) x
   where coalesce((j ->> 'is_import')::boolean, false) or coalesce(j ->> 'incoterm', j ->> 'bill_of_lading', j ->> 'customs_declaration_no') is not null;
  if bad > 0 then raise exception 'cmp: % purchases are import invoices', bad; end if;
  select count(*) into bad from (select w from tests.cmp_log where w like '% chain %one more: %') x where w not like '%"max": 0%' or w not like '%exceeds_invoice%';
  if bad > 0 then raise exception 'cmp: % chains did not end at nothing', bad; end if;
  select count(*) into bad from public.purchase_returns x where to_jsonb(x) ->> 'claim_settlement_id' is not null or coalesce((to_jsonb(x) ->> 'freight_amount')::numeric, 0) <> 0 or to_jsonb(x) ->> 'cancelled_at' is not null;
  if bad > 0 then raise exception 'cmp: % returns of an immediate purchase know of a claim', bad; end if;
  if to_regclass('public.receipt_notes') is null then raise notice 'cmp: a database before T013: no papers'; return; end if;
  execute $q$ select count(*) filter (where p.notes <> 1 or not p.ok), count(*) from (
     select i.id, (select count(*) from public.receipt_notes g where g.invoice_id = i.id) as notes,
            coalesce((select g.warehouse_id = i.warehouse_id and g.kind = 'immediate' and g.note_date = i.invoice_date and g.supplier_id = i.supplier_id and g.branch_id = i.branch_id and (g.status = 'reversed') = (i.status = 'cancelled')
                             and (select jsonb_agg(jsonb_build_array(x.invoice_line_id, x.item_id, x.unit_id, x.qty, x.factor, x.base_qty, x.batch_id, x.remaining_base, x.stock_move_id) order by x.line_no) from public.receipt_note_lines x where x.note_id = g.id)
                                 = (select jsonb_agg(jsonb_build_array(l.id, l.item_id, l.unit_id, l.qty, l.factor, l.base_qty, l.batch_id, 0::numeric(20, 6), null) order by l.line_no) from public.purchase_invoice_lines l where l.invoice_id = i.id)
                        from public.receipt_notes g where g.invoice_id = i.id limit 1), false) as ok
       from public.purchase_invoices i where i.company_id in (select id from tests.cmp_co) and i.number is not null) p $q$ into bad, n;
  if bad > 0 then raise exception 'cmp: % of % purchases have not the paper they should have', bad, n; end if;
  raise notice 'cmp: % posted purchases, each with its paper', n;
end $$;
