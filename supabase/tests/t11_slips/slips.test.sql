-- T011: the stock slips (migration 20270125000001, report_stock_slips).
--   sl_01 every source on one company: each slip's row, and for every item and warehouse the slips' quantities = stock_balances
--   sl_02 who sees what: cost by no filter without inventory.cost.view, branches, companies, suppliers' names, anon
--   sl_03 paging: the pages of any size give the whole list once, in order; the period backwards over months
--   sl_04 POS: one row a shift and warehouse, its sales add up to it; a cancelled till sale and a sale without a known shift stand alone
--   sl_05 the filters and their refusals
--   sl_06 the lines: the document's unit, batches, the base unit when the document's is not whole
-- Helpers: tests.pos_* (pos), sinv_* (sales), sret_* (sales_returns), prt_* (purchases_returns), tr_* / ad_* / cn_* / sv_* / os_* / stk_* (inventory).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.sl(r jsonb, p_user text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.report_stock_slips(tests.tr_k(r, 'company'), p_filters);
  perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.sl_err(r jsonb, p_user text, p_filters jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := tests.inv_err(format('select public.report_stock_slips(%L, %L::jsonb)', tests.tr_k(r, 'company'), p_filters));
  perform tests.as_postgres();
  return v;
end $$;

-- the rows as «source type:in|out:items[:r]», sorted
create or replace function tests.sl_txt(p jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg(t, ' ' order by t collate "C"), '') from (
    select (e ->> 'source') || ':' || (e ->> 'direction') || ':' || (e ->> 'items') || case when (e ->> 'reversal')::boolean then ':r' else '' end as t
      from jsonb_array_elements(p -> 'rows') e) x $$;

-- every key of a jsonb value, at any depth
create or replace function tests.sl_keys(p jsonb)
returns text[] language sql immutable as $$
  with recursive n(v) as (
    select p
    union all
    select x.v from n cross join lateral (
      select e.value as v from jsonb_each(case when jsonb_typeof(n.v) = 'object' then n.v else '{}'::jsonb end) e
      union all
      select e.value from jsonb_array_elements(case when jsonb_typeof(n.v) = 'array' then n.v else '[]'::jsonb end) e) x)
  select array_agg(distinct k) from n cross join lateral jsonb_object_keys(case when jsonb_typeof(n.v) = 'object' then n.v else '{}'::jsonb end) k $$;

-- one company with a document of every kind that moves stock, each through its own RPC (the fixture's own stock is a source nobody knows)
create or replace function tests.sl_world(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.pos_new(p_email); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); t uuid := tests.tr_k(r, 't');
  p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); wc text; v jsonb; d uuid; s1 uuid; s2 uuid; o jsonb;
begin
  perform tests.as_postgres();
  set constraints all immediate;                         -- the reasons of a new company are written at the end of its transaction (as in tests.sv_new)
  set constraints all deferred;
  select code into wc from public.warehouses where id = tests.tr_k(r, 'w');
  r := r || jsonb_build_object(
    'ri', (select id from public.stock_voucher_reasons where company_id = c and direction = 'issue' and name_ar = 'عينات وهدايا'),
    'rr', (select id from public.stock_voucher_reasons where company_id = c and direction = 'receipt' and name_ar = 'فائض وتسوية'));
  -- opening stock, applied and undone
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.opening_stock_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(tests.os_row(wc, 'C1', 'حبة', 7, 3))));
  r := r || jsonb_build_object('op', coalesce(v ->> 'opening_id', v ->> 'id'));
  perform public.opening_stock_undo(c, tests.tr_k(r, 'op'), 'خطأ');
  v := public.opening_stock_apply(c, jsonb_build_object('request_id', gen_random_uuid(), 'rows', jsonb_build_array(tests.os_row(wc, 'C1', 'حبة', 9, 3))));
  r := r || jsonb_build_object('op2', coalesce(v ->> 'opening_id', v ->> 'id'));
  -- a purchase invoice of two lines (cartons; a new batch), a return of a part; another invoice, cancelled
  r := r || jsonb_build_object('s1', public.supplier_upsert(c, '{"name":"مورد الخرطوم","currency":"SDG"}'::jsonb) -> 'id');
  v := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(bi, 3, 240, jsonb_build_object('unit_id', k)),
                                                tests.prt_il(t, 10, 5, jsonb_build_object('batch_no', 'L1', 'expiry_date', tests.dd_today() + 60))));
  r := r || jsonb_build_object('pi', v -> 'id');
  perform tests.as_postgres();
  v := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', r -> 'pi', 'kind', 'goods', 'lines', jsonb_build_array(jsonb_build_object(
         'original_line_id', (select id from public.purchase_invoice_lines where invoice_id = tests.tr_k(r, 'pi') and item_id = bi), 'qty', 1))));
  r := r || jsonb_build_object('pr', v -> 'id');
  v := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(a, 4, 11)));
  r := r || jsonb_build_object('pic', v -> 'id');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_invoice_cancel(c, tests.tr_k(r, 'pic'), 'خطأ');
  -- a sale (two items), a return of a part; another sale, cancelled
  v := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 5, 25), tests.sinv_l(bi, 14, 30)));
  r := r || jsonb_build_object('si', v -> 'id');
  v := tests.sret_post(r, 'user', tests.sret_pl(tests.tr_k(r, 'si'), jsonb_build_array(tests.sret_l(tests.sret_lid(tests.tr_k(r, 'si')), 2)), jsonb_build_array(tests.sinv_p('cash', 50))));
  r := r || jsonb_build_object('sr', v -> 'id');
  v := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25)));
  r := r || jsonb_build_object('sic', v -> 'id');
  perform tests.sinv_cancel(r, 'user', tests.tr_k(r, 'sic'));
  -- transfers: to the other warehouse of the branch at once; to branch B in two steps with a shortage; one sent and cancelled
  d := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(a, p, 6)));
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_transfer_send(c, d);
  r := r || jsonb_build_object('tr1', d);
  d := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 8), tests.tr_line(bi, k, 1)));
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_transfer_send(c, d);
  perform tests.as_postgres();
  v := (select jsonb_agg(jsonb_build_object('line_id', l.id, 'qty_received', case when l.item_id = a then 7 else l.qty end) || case when l.item_id = a then '{"note":"كسر"}'::jsonb else '{}' end)
          from public.stock_transfer_lines l where l.transfer_id = d);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_receive(c, d, jsonb_build_object('request_id', gen_random_uuid(), 'lines', v));
  r := r || jsonb_build_object('tr2', d);
  d := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(a, p, 2)));
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_transfer_send(c, d); perform public.stock_transfer_cancel(c, d, 'رجع');
  r := r || jsonb_build_object('tr3', d);
  -- a write-off and its reversal
  v := tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, p, 3))));
  r := r || jsonb_build_object('wo', coalesce(v ->> 'id', v ->> 'adjustment_id'));
  v := tests.ad_rev(r, 'user', tests.tr_k(r, 'wo'), 'خطأ', null, gen_random_uuid());
  r := r || jsonb_build_object('wor', coalesce(v ->> 'id', v ->> 'reversal_id'));
  -- manual vouchers
  v := tests.sv_save(r, 'user', tests.sv_pl(r, 'issue', 'w', 'ri', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('request_id', gen_random_uuid())));
  r := r || jsonb_build_object('vi', v -> 'id'); perform tests.sv_post(r, 'user', (v ->> 'id')::uuid, gen_random_uuid());
  v := tests.sv_save(r, 'user', tests.sv_pl(r, 'receipt', 'wb', 'rr', jsonb_build_array(tests.sv_l(bi, k, 2)), jsonb_build_object('request_id', gen_random_uuid())));
  r := r || jsonb_build_object('vr', v -> 'id'); perform tests.sv_post(r, 'user', (v ->> 'id')::uuid, gen_random_uuid());
  -- a count of the main warehouse: one item over, one short
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := tests.cn_start(r, 'user', 'w', jsonb_build_object('item_ids', jsonb_build_array(a, bi), 'request_id', gen_random_uuid()));
  perform tests.as_postgres();
  perform tests.cn_rec(r, 'user', d, (select jsonb_agg(tests.cn_l(l.item_id, l.book_qty_at_start + case when l.item_id = a then 1 else -2 end)) from public.stock_count_lines l where l.count_id = d));
  perform public.stock_count_submit(c, d); perform public.stock_count_post(c, d);
  r := r || jsonb_build_object('cn', d);
  -- the till: a shift of three sales, one cancelled later; and a sale whose shift the server does not know
  s1 := gen_random_uuid(); s2 := gen_random_uuid();
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object(
         'shifts', jsonb_build_array(tests.pos_shift(r, 't1', 0, jsonb_build_object('client_uuid', s1))),
         'invoices', jsonb_build_array(
           tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(a, 1, 25)), 25, null, jsonb_build_object('shift_client_uuid', s1)),
           tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(a, 2, 25), tests.pos_l(bi, 3, 30)), 140, null, jsonb_build_object('shift_client_uuid', s1)),
           tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(bi, 1, 30)), 30, null, jsonb_build_object('shift_client_uuid', s1)),
           tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(a, 1, 25)), 25, null, jsonb_build_object('shift_client_uuid', s2)))));
  perform tests.as_postgres();
  r := r || jsonb_build_object('sh', s1, 'sync', o, 'p3', (select id from public.sales_invoices where company_id = c and number = 'MAIN1-000003'),
                               'p4', (select id from public.sales_invoices where company_id = c and number = 'MAIN1-000004'));
  -- a till's sale cancelled before 20270129000001 refused it: by the function without that refusal, which is put back at once
  execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if v_doc.origin = ''pos'' then', 'if false then');
  perform tests.sinv_cancel(r, 'user', tests.tr_k(r, 'p3'));
  perform tests.as_postgres();
  execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if false then', 'if v_doc.origin = ''pos'' then');
  return r;
end $$;

-- ------------------------------------------------------------------ 01 every source; the slips add up to the balances
create or replace function tests.test_sl_01_every_source()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl01@x.test'); c uuid := tests.tr_k(r, 'company'); all_ jsonb; x jsonb; q jsonb := '{}'; bad text;
begin
  return next is(tests.pos_st(r -> 'sync'), 'posted posted posted posted posted', 'the till''s documents are posted');
  all_ := tests.sl(r, 'user', '{"limit":500}');
  return next is(tests.sl_txt(all_ || jsonb_build_object('rows', (select jsonb_agg(e) from jsonb_array_elements(all_ -> 'rows') e where e ->> 'source' <> 'other'))),
    'manual_issue:out:1 manual_receipt:in:1 opening:in:1 opening:in:1 opening:out:1:r pos:in:1:r pos:out:1 pos:out:2 '
    'purchase_invoice:in:1 purchase_invoice:in:2 purchase_invoice:out:1:r purchase_return:out:1 '
    'sales_invoice:in:1:r sales_invoice:out:1 sales_invoice:out:2 sales_return:in:1 '
    'stock_count:in:1 stock_count:out:1 stock_transfer:in:1 stock_transfer:in:1:r stock_transfer:in:2 stock_transfer:out:1 stock_transfer:out:1 stock_transfer:out:2 '
    'write_off:in:1:r write_off:out:1', 'a slip for every document, warehouse and direction');
  return next ok(exists (select 1 from jsonb_array_elements(all_ -> 'rows') e where e ->> 'source' = 'other'), 'a source nobody knows still has its slips');
  -- no kind of source is written that the page does not know: the source types of the moves = the ones above
  return next is((select string_agg(distinct m.source_type, ' ' order by m.source_type) from public.stock_moves m where m.company_id = c
                   and m.source_type <> all (select e ->> 'source_type' from jsonb_array_elements(all_ -> 'rows') e where e ->> 'source' = 'other')),
                 'opening_stock opening_stock_undo purchase_invoice purchase_return sales_invoice sales_return stock_adjustment stock_adjustment_reversal stock_count stock_transfer stock_transfer_cancel stock_voucher',
                 'the source types of the moves');
  -- every slip's lines, summed per warehouse and item, are the balance
  for x in select e from jsonb_array_elements(all_ -> 'rows') e loop
    q := (select jsonb_object_agg(k, v) from (
            select k, sum(v) as v from (
              select key as k, value::text::numeric as v from jsonb_each(q)
              union all
              select (x ->> 'warehouse_id') || ' ' || (l ->> 'item_id'), case when x ->> 'direction' = 'in' then 1 else -1 end * (l ->> 'base_qty')::numeric
                from jsonb_array_elements(tests.sl(r, 'user', jsonb_build_object('source_id', x -> 'source_id', 'source_type', x -> 'source_type', 'direction', x -> 'direction',
                       'warehouse_ids', jsonb_build_array(x -> 'warehouse_id'), 'lines', true)) #> '{rows,0,lines}') l) y group by k) z);
  end loop;
  with b as (select b.warehouse_id || ' ' || b.item_id as k, sum(b.qty) as v from public.stock_balances b
               join public.warehouses w on w.id = b.warehouse_id and w.kind = 'normal' where b.company_id = c group by 1)
  select string_agg(coalesce(b.k, e.key) || ' ' || coalesce(b.v::text, '-') || ' ' || coalesce(e.value::text, '-'), '; ') into bad
    from b full join jsonb_each(q) e on e.key = b.k where coalesce(b.v, 0) <> coalesce(e.value::text::numeric, 0);
  return next is(bad, null, 'for every item and warehouse the slips'' quantities = the balance');
  return next ok((select count(*) from jsonb_each(q)) >= 7, 'over ' || (select count(*) from jsonb_each(q)) || ' pairs of warehouse and item');
  -- the numbers and the other side
  return next is((select count(*)::int from jsonb_array_elements(all_ -> 'rows') e where e ->> 'number' is null and e ->> 'source' not in ('opening', 'other') and e ->> 'source_type' <> 'pos_shift'), 0,
                 'every document but an opening stock and a shift has its number');
  x := tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'tr2'));
  return next is((select string_agg((e ->> 'direction') || ' ' || (e ->> 'warehouse_name') || ' <> ' || (e #>> '{party,name}'), ', ' order by e ->> 'direction') from jsonb_array_elements(x -> 'rows') e),
                 (select 'in مخزن ب <> ' || name_ar || ', out ' || name_ar || ' <> مخزن ب' from public.warehouses where id = tests.tr_k(r, 'w')), 'a transfer: a slip in each warehouse, facing the other; the transit store is in none');
  return next is(tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'pi')) #>> '{rows,0,party,name}', 'مورد الخرطوم', 'a purchase names the supplier');
  return next ok(tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'si')) #>> '{rows,0,party,name}' is not null, 'a sale names the customer');
  -- a value is what the document posted, positive
  return next is((select string_agg(distinct sign((e ->> 'value')::numeric)::text, ' ') from jsonb_array_elements(all_ -> 'rows') e), '1', 'the values are positive in both directions');
  return next is((select sum(case when e ->> 'direction' = 'in' then 1 else -1 end * (e ->> 'value')::numeric) from jsonb_array_elements(all_ -> 'rows') e),
                 (select sum(k.cost_amount) from public.stock_moves m join public.stock_move_costs k on k.move_id = m.id join public.warehouses w on w.id = m.warehouse_id and w.kind = 'normal' where m.company_id = c),
                 '... and add up to the cost of the moves');
end $$;

-- ------------------------------------------------------------------ 02 who sees what
create or replace function tests.test_sl_02_who()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl02@x.test'); c uuid := tests.tr_k(r, 'company'); o2 uuid; c2 uuid; v jsonb; f jsonb; u text; n int := 0; bad int := 0;
begin
  -- no cost key for the storekeeper and the cashier, whatever the filter; cost_visible says so
  for u, f in select x.u, y.f from (values ('km_u'), ('cash_u')) x(u), (values ('{}'::jsonb), ('{"limit":500}'), ('{"source":"purchase_invoice"}'), ('{"source":"manual_receipt"}'), ('{"direction":"in"}'),
        (jsonb_build_object('source_id', r -> 'pi', 'lines', true)), (jsonb_build_object('source_id', r -> 'si', 'lines', true)), (jsonb_build_object('source_id', r -> 'cn', 'lines', true)),
        (jsonb_build_object('source_id', r -> 'sh', 'source_type', 'pos_shift', 'lines', true)), (jsonb_build_object('shift_id', r -> 'sh')), (jsonb_build_object('number', 'MAIN')),
        (jsonb_build_object('item_id', r -> 'a')), (jsonb_build_object('user_id', r -> 'user'))) y(f) loop
    v := tests.sl(r, u, f);
    n := n + jsonb_array_length(v -> 'rows');
    if v -> 'cost_visible' <> 'false'::jsonb or tests.sl_keys(v) && array['value', 'cost', 'cost_amount', 'unit_cost_base', 'unit_cost'] then bad := bad + 1; end if;
  end loop;
  return next is(bad, 0, 'no cost key by any filter');
  return next ok(n > 40, 'over ' || n || ' rows');
  v := tests.sl(r, 'mgr_u', jsonb_build_object('source_id', r -> 'pi', 'lines', true));
  return next ok(v #> '{rows,0}' ? 'value' and v #> '{rows,0,lines,0}' ? 'value', 'who holds inventory.cost.view gets the slip''s value and each line''s');
  perform tests.sinv_role(r, 'inventory.cost.view', false);
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false)
    on conflict (company_id, role_code, permission) do update set granted = false;
  return next ok(not tests.sl_keys(tests.sl(r, 'mgr_u', '{"limit":500}')) && array['value'], '... and none once the owner takes it away');
  -- branches: the storekeeper of B sees the slips of B's warehouse only, also when he names another's document, warehouse or branch
  v := tests.sl(r, 'kb_u', '{"limit":500}');
  return next is((select string_agg(distinct e ->> 'warehouse_id', ' ') from jsonb_array_elements(v -> 'rows') e), r ->> 'wb', 'a member of branch B: the slips of B''s warehouse only');
  return next is(tests.sl_txt(v), 'manual_receipt:in:1 stock_transfer:in:2', '... the transfer it received and its own voucher');
  return next is((select count(*)::int from unnest(array['si', 'pi', 'cn', 'tr1', 'wo']) k where jsonb_array_length(tests.sl(r, 'kb_u', jsonb_build_object('source_id', r -> k, 'lines', true)) -> 'rows') > 0), 0,
                 'another branch''s document by its id: no slip');
  return next is(jsonb_array_length(tests.sl(r, 'kb_u', jsonb_build_object('branch_ids', jsonb_build_array(r -> 'main'))) -> 'rows')
                 + jsonb_array_length(tests.sl(r, 'kb_u', jsonb_build_object('warehouse_ids', jsonb_build_array(r -> 'w'))) -> 'rows')
                 + jsonb_array_length(tests.sl(r, 'kb_u', jsonb_build_object('number', 'MAIN1-000001')) -> 'rows')
                 + jsonb_array_length(tests.sl(r, 'kb_u', jsonb_build_object('shift_id', r -> 'sh')) -> 'rows'), 0, '... nor by its branch, warehouse, number or shift');
  -- a supplier's name: the storekeeper signs for his goods; a cashier reads no supplier
  f := jsonb_build_object('source_id', r -> 'pi');
  return next is(tests.sl(r, 'km_u', f) #>> '{rows,0,party,name}', 'مورد الخرطوم', 'the storekeeper gets the supplier''s name');
  return next is(tests.sl(r, 'cash_u', f) #> '{rows,0,party}', 'null'::jsonb, 'a cashier does not');
  -- another company, a stranger, anon
  o2 := tests.create_user('sl02b@x.test'); c2 := tests.create_company_fixture(o2);
  perform tests.as_user(o2);
  return next is(tests.inv_err(format('select public.report_stock_slips(%L)', c)) ->> 'code', 'NOT_A_MEMBER', 'another company''s owner: refused');
  return next is(jsonb_array_length(public.report_stock_slips(c2, jsonb_build_object('source_id', r -> 'si')) -> 'rows'), 0, '... and finds none of its documents from his own');
  perform tests.as_anon();
  return next is(tests.inv_err(format('select public.report_stock_slips(%L)', c)) ->> 'code', 'permission denied for function report_stock_slips', 'anon cannot run it');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 03 paging
create or replace function tests.test_sl_03_paging()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl03@x.test'); c uuid := tests.tr_k(r, 'company'); whole jsonb; pages jsonb; v jsonb; a jsonb; n int; i int; f jsonb; m record; t uuid;
begin
  -- older documents, months apart, straight into the moves of a source of their own
  for i in 1 .. 30 loop
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), tests.tr_k(r, 'ci'), 1, 5);
  end loop;
  alter table public.stock_moves disable trigger user;
  for m in select id, row_number() over (order by id) as rn from public.stock_moves where company_id = c and item_id = tests.tr_k(r, 'ci') and source_type <> 'opening_stock' and source_type <> 'opening_stock_undo' loop
    update public.stock_moves set move_date = move_date - make_interval(days => (m.rn * m.rn / 3)::int) where id = m.id;
  end loop;
  alter table public.stock_moves enable trigger user;
  f := jsonb_build_object('from', tests.dd_today() - 1000);
  whole := (tests.sl(r, 'user', f || '{"limit":500}') -> 'rows');
  return next ok(jsonb_array_length(whole) > 55, jsonb_array_length(whole) || ' slips over ten months');
  return next is(whole, (select jsonb_agg(e order by (e ->> 'at')::timestamptz desc, ((e ->> 'source_type') || '.' || (e ->> 'source_id') || '.' || (e ->> 'warehouse_id') || '.' || (e ->> 'direction')) collate "C")
                           from jsonb_array_elements(whole) e), 'newest first, then by the slip''s key');
  foreach n in array array[1, 7, 50] loop
    pages := '[]'; a := null; i := 0;
    loop
      v := tests.sl(r, 'user', f || jsonb_build_object('limit', n) || case when a is null then '{}' else jsonb_build_object('after', a) end);
      pages := pages || (v -> 'rows'); i := i + 1; a := v -> 'next';
      exit when not (v ->> 'truncated')::boolean or i > 200;
    end loop;
    return next is(pages, whole, 'pages of ' || n || ' give the same slips once each');
    return next is(v -> 'next', 'null'::jsonb, '... and the last says there is no other');
  end loop;
  -- the default period is the fiscal year up to today, said in the answer
  v := tests.sl(r, 'user');
  return next is((v ->> 'to')::date, tests.dd_today(), 'the period ends today');
  return next is((v ->> 'from')::date, (select start_date from public.fiscal_years where company_id = c and tests.dd_today() between start_date and end_date), '... and starts with the fiscal year');
end $$;

-- ------------------------------------------------------------------ 04 the sales of a shift
create or replace function tests.test_sl_04_pos()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl04@x.test'); c uuid := tests.tr_k(r, 'company'); g jsonb; s jsonb; v jsonb; f jsonb; before int;
begin
  select e into g from jsonb_array_elements(tests.sl(r, 'user', '{"source":"pos","limit":500}') -> 'rows') e where e ->> 'source_type' = 'pos_shift';
  return next is(jsonb_build_array(g -> 'source_id', g -> 'documents', g -> 'items', g -> 'direction', g #> '{shift,terminal_code}'), jsonb_build_array(r -> 'sh', 3, 2, 'out', 'MAIN1'),
                 'the shift is one row: its three sales, two items, the till');
  s := tests.sl(r, 'user', jsonb_build_object('shift_id', r -> 'sh', 'direction', 'out'));
  return next is((select string_agg(e ->> 'number', ' ' order by e ->> 'number') from jsonb_array_elements(s -> 'rows') e), 'MAIN1-000001 MAIN1-000002 MAIN1-000003', 'it opens to its sales');
  return next is((select sum((e ->> 'value')::numeric) from jsonb_array_elements(s -> 'rows') e), (g ->> 'value')::numeric, '... whose values add up to it');
  f := jsonb_build_object('source_id', r -> 'sh', 'source_type', 'pos_shift', 'lines', true);
  v := tests.sl(r, 'user', f);
  return next is((select string_agg((l ->> 'code') || ' ' || (l ->> 'base_qty'), ', ' order by l ->> 'code') from jsonb_array_elements(v #> '{rows,0,lines}') l), 'A1 3, B1 4', 'its lines: each item''s sum');
  return next is((select sum((l ->> 'base_qty')::numeric) from jsonb_array_elements(s -> 'rows') e,
                         jsonb_array_elements(tests.sl(r, 'user', jsonb_build_object('source_id', e -> 'source_id', 'direction', 'out', 'lines', true)) #> '{rows,0,lines}') l),
                 7::numeric, '... which is what its sales took out');
  return next is(tests.sl_txt(tests.sl(r, 'user', '{"source":"pos","limit":500}')), 'pos:in:1:r pos:out:1 pos:out:2',
                 'the cancelled sale''s return stands alone, and so does the sale whose shift is not known');
  return next is(tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'p4')) #>> '{rows,0,number}', 'MAIN1-000004', '... with its own number');
  return next is((select count(*)::int from jsonb_array_elements(tests.sl(r, 'user', '{"source":"sales_invoice","limit":500}') -> 'rows') e where e ->> 'number' like 'MAIN1-%'), 0, 'a till sale is not listed as a sales invoice');
  -- a sale after midnight: the shift is still one row, on the day of its last sale
  alter table public.stock_moves disable trigger user;
  update public.stock_moves m set move_date = m.move_date - interval '1 day' from public.sales_invoices i where i.id = m.source_id and i.number = 'MAIN1-000001' and m.company_id = c;
  alter table public.stock_moves enable trigger user;
  v := tests.sl(r, 'user', jsonb_build_object('source', 'pos', 'direction', 'out', 'from', tests.dd_today(), 'to', tests.dd_today()));
  return next is((select e -> 'documents' from jsonb_array_elements(v -> 'rows') e where e ->> 'source_type' = 'pos_shift'), '3'::jsonb, 'a shift over midnight is whole on the day it ended');
  v := tests.sl(r, 'user', jsonb_build_object('source', 'pos', 'direction', 'out', 'from', tests.dd_today() - 1, 'to', tests.dd_today() - 1));
  return next is(v -> 'rows', '[]'::jsonb, '... and not listed again the day before');
  -- the moves are as they were
  perform tests.as_postgres();
  before := (select count(*) from public.stock_moves where company_id = c);
  perform tests.sl(r, 'user', '{"limit":500}');
  return next is((select count(*)::int from public.stock_moves where company_id = c), before, 'reading writes nothing');
end $$;

-- ------------------------------------------------------------------ 05 the filters
create or replace function tests.test_sl_05_filters()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl05@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; n text; x record; k text;
begin
  for x in select * from (values ('sales_invoice', 'sales_invoice:in:1:r sales_invoice:out:1 sales_invoice:out:2'), ('sales_return', 'sales_return:in:1'),
      ('purchase_invoice', 'purchase_invoice:in:1 purchase_invoice:in:2 purchase_invoice:out:1:r'), ('purchase_return', 'purchase_return:out:1'),
      ('stock_transfer', 'stock_transfer:in:1 stock_transfer:in:1:r stock_transfer:in:2 stock_transfer:out:1 stock_transfer:out:1 stock_transfer:out:2'),
      ('stock_count', 'stock_count:in:1 stock_count:out:1'), ('write_off', 'write_off:in:1:r write_off:out:1'), ('opening', 'opening:in:1 opening:in:1 opening:out:1:r'),
      ('manual_issue', 'manual_issue:out:1'), ('manual_receipt', 'manual_receipt:in:1')) t(s, w) loop
    return next is(tests.sl_txt(tests.sl(r, 'user', jsonb_build_object('source', x.s))), x.w, 'source ' || x.s);
  end loop;
  return next is((select string_agg(distinct e ->> 'source', ' ') from jsonb_array_elements(tests.sl(r, 'user', '{"source":"other"}') -> 'rows') e), 'other', 'source other: what is not known');
  return next is((select string_agg(distinct e ->> 'direction', ' ') from jsonb_array_elements(tests.sl(r, 'user', '{"direction":"out"}') -> 'rows') e), 'out', 'direction');
  return next is((select string_agg(distinct e ->> 'warehouse_id', ' ') from jsonb_array_elements(tests.sl(r, 'user', jsonb_build_object('warehouse_ids', jsonb_build_array(r -> 'w2'))) -> 'rows') e), r ->> 'w2', 'warehouse');
  return next is((select string_agg(distinct e ->> 'branch_id', ' ') from jsonb_array_elements(tests.sl(r, 'user', jsonb_build_object('branch_ids', jsonb_build_array(r -> 'b'))) -> 'rows') e), r ->> 'b', 'branch');
  v := tests.sl(r, 'user', jsonb_build_object('item_id', r -> 't'));
  return next is(tests.sl_txt(v), 'purchase_invoice:in:2', 'an item: the slips it is in, each still whole');
  return next is((select string_agg(distinct e ->> 'created_by', ' ') from jsonb_array_elements(tests.sl(r, 'user', jsonb_build_object('user_id', r -> 'cash_u')) -> 'rows') e), r ->> 'cash_u', 'who recorded it');
  -- a number: exact in any case, else the ones that contain it; any date
  perform tests.as_postgres();
  n := (select number from public.sales_invoices where id = tests.tr_k(r, 'si'));
  v := tests.sl(r, 'user', jsonb_build_object('number', lower(n)));
  return next is((select string_agg(distinct e ->> 'number', ' ') from jsonb_array_elements(v -> 'rows') e), n, 'an exact number, in any case');
  return next is(v -> 'from', 'null'::jsonb, '... at any date');
  return next is(tests.sl(r, 'user', jsonb_build_object('number', '000002', 'source', 'pos')) #>> '{rows,0,number}', 'MAIN1-000002', 'a part of a number, in one source: the sale itself');
  return next is(tests.sl(r, 'user', '{"number":"لا يوجد"}') -> 'rows', '[]'::jsonb, 'no such number: nothing');
  return next is(tests.sl(r, 'user', jsonb_build_object('from', tests.dd_today() - 400, 'to', tests.dd_today() - 390)) -> 'rows', '[]'::jsonb, 'an empty period');
  -- refusals
  for k, v in select * from (values ('source', '{"source":"x"}'::jsonb), ('direction', '{"direction":"up"}'), ('user_id', '{"user_id":"1"}'), ('source_id', '{"source_id":5}'), ('lines', '{"lines":true}'),
      ('limit', '{"limit":501}'), ('limit', '{"limit":0}'), ('after', '{"after":{"at":"x","key":"y"}}'), ('source_type', '{"source_type":"sales_invoice"}'), ('from', '{"from":"25/12/2026"}'),
      ('item_id', jsonb_build_object('item_id', gen_random_uuid())), ('number', '{"number":7}'), ('filters', '{"wherehouse":1}')) t(k, v) loop
    return next is(tests.sl_err(r, 'user', v) #>> '{detail,errors,0,field}', k, 'refused: ' || v::text);
  end loop;
  return next is(tests.sl_err(r, 'user', '{"wherehouse":1}') #>> '{detail,errors,0,code}', 'unknown_key', 'a misspelt filter is never ignored');
end $$;

-- ------------------------------------------------------------------ 06 the lines
create or replace function tests.test_sl_06_lines()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl06@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; bi uuid := tests.tr_k(r, 'bi'); k uuid := tests.tr_k(r, 'carton'); tk jsonb; d uuid;
begin
  v := tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'pi', 'lines', true)) #> '{rows,0,lines}';
  return next is((select string_agg(concat_ws(' ', l ->> 'code', l ->> 'qty', l ->> 'unit_ar', l ->> 'base_qty', l ->> 'base_unit_ar', l ->> 'batch_no', l ->> 'expiry_date'), ', ' order by l ->> 'code') from jsonb_array_elements(v) l),
                 'B1 3 كرتونة 36 حبة, T1 10 حبة 10 حبة L1 ' || (tests.dd_today() + 60), 'the invoice''s own unit, the base quantity, the batch and its expiry');
  -- a carton split over two batches: 5 of one, 7 of the other, in pieces
  perform tests.as_postgres();
  tk := tests.sinv_tracked(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.item_upsert(c, jsonb_build_object('id', tk -> 'item', 'units', jsonb_build_array(jsonb_build_object('unit_id', r -> 'piece', 'factor', 1), jsonb_build_object('unit_id', k, 'factor', 12))));
  v := tests.sv_save(r, 'user', tests.sv_pl(r, 'issue', 'w', 'ri', jsonb_build_array(tests.sv_l((tk ->> 'item')::uuid, k, 1)), jsonb_build_object('request_id', gen_random_uuid())));
  d := (v ->> 'id')::uuid; perform tests.sv_post(r, 'user', d, gen_random_uuid());
  v := tests.sl(r, 'km_u', jsonb_build_object('source_id', d, 'lines', true)) #> '{rows,0,lines}';
  return next is((select string_agg(concat_ws(' ', l ->> 'batch_no', l ->> 'qty', l ->> 'unit_ar'), ', ' order by l ->> 'batch_no') from jsonb_array_elements(v) l), 'LOT-1 5 حبة, LOT-2 7 حبة',
                 'one carton taken from two batches: each batch in pieces');
  return next is((select count(*)::int from jsonb_array_elements(tests.sl(r, 'user', '{"limit":500}') -> 'rows') e where e ? 'lines'), 0, 'the list carries no lines');
end $$;

-- ------------------------------------------------------------------ 07 a part of a number is cut after the filters, and says so (review M1)
create or replace function tests.test_sl_07_number_cut()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.tr_new('sl07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v jsonb; f jsonb;
begin
  perform tests.as_postgres();
  -- 205 counts of the main warehouse, made after one of B and one of forty days ago: each takes one piece in and one out, so no balance changes
  create temp table sl_n on commit drop as
    select gen_random_uuid() as id, 'ZZ-' || g as number, tests.tr_k(r, 'w') as wh, tests.tr_k(r, 'main') as br, now() as at, now() + make_interval(secs => g) as made from generate_series(1, 205) g
    union all select gen_random_uuid(), 'ZZ-OLD-B', tests.tr_k(r, 'wb'), tests.tr_k(r, 'b'), now(), now() - interval '1 day'
    union all select gen_random_uuid(), 'ZZ-PAST', tests.tr_k(r, 'w'), tests.tr_k(r, 'main'), now() - interval '40 days', now() - interval '40 days';
  insert into public.stock_counts (id, company_id, number, warehouse_id, branch_id, scope, status, started_at, submitted_at, posted_at, created_at)
    select id, c, number, wh, br, '{"kind":"all"}', 'posted', made, made, made, made from sl_n;
  insert into public.stock_moves (company_id, branch_id, warehouse_id, item_id, move_date, qty, move_type, source_type, source_id)
    select c, br, wh, a, at, q, 'count_adjust', 'stock_count', id from sl_n, (values (1), (-1)) x(q);
  insert into public.stock_move_costs (move_id, company_id, unit_cost_base) select m.id, c, 0 from public.stock_moves m join sl_n on sl_n.id = m.source_id;
  v := tests.sl(r, 'user', '{"number":"zz-","limit":500}');
  return next is(jsonb_build_array(jsonb_array_length(v -> 'rows'), v -> 'number_cut'), '[400, true]', '207 documents match: the 200 newest, and the answer says there are more');
  return next is(tests.sl(r, 'user', '{"number":"ZZ-1","limit":500}') -> 'number_cut', 'false', 'an exact number is never cut');
  v := tests.sl(r, 'kb_u', '{"number":"ZZ"}');
  return next is(jsonb_build_array((select jsonb_agg(distinct e -> 'number') from jsonb_array_elements(v -> 'rows') e), v -> 'number_cut'), '[["ZZ-OLD-B"], false]', 'the storekeeper of B finds his own, though 200 newer ones match elsewhere');
  f := jsonb_build_object('number', 'ZZ', 'from', tests.dd_today() - 60, 'to', tests.dd_today() - 30);
  v := tests.sl(r, 'user', f);
  return next is(jsonb_build_array((select jsonb_agg(distinct e -> 'number') from jsonb_array_elements(v -> 'rows') e), v -> 'number_cut'), '[["ZZ-PAST"], false]', 'a past month finds its document');
  return next is(jsonb_array_length(tests.sl(r, 'user', f || '{"source":"stock_count"}') -> 'rows'), 2, '... with its source too');
  v := tests.sl(r, 'user', '{"number":"ZZ","source":"write_off"}');
  return next is(jsonb_build_array(v -> 'rows', v -> 'number_cut'), '[[], false]', 'another source: nothing, and nothing cut');
  v := tests.sl(r, 'user', jsonb_build_object('number', 'ZZ', 'warehouse_ids', jsonb_build_array(r -> 'wb')));
  return next is(jsonb_array_length(v -> 'rows'), 2, 'a warehouse');
end $$;

-- ------------------------------------------------------------------ 08 names and shift facts by role (review M2), one name for one customer (L1)
create or replace function tests.test_sl_08_names()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl08@x.test'); c uuid := tests.tr_k(r, 'company'); x record; v jsonb; s jsonb; d uuid;
begin
  r := r || jsonb_build_object('hr_u', tests.create_user('hr.sl08@x.test'), 'ac_u', tests.create_user('ac.sl08@x.test'));
  perform tests.add_member(c, tests.tr_k(r, 'hr_u'), 'hr', null);
  perform tests.add_member(c, tests.tr_k(r, 'ac_u'), 'accountant', null);
  for x in select * from (values ('user', true, true, true), ('mgr_u', true, true, true), ('km_u', true, true, true), ('ac_u', true, true, true), ('cash_u', true, false, true), ('hr_u', false, false, false))
             t(u, customer, supplier, shift) loop
    return next is(tests.sl(r, x.u, jsonb_build_object('source_id', r -> 'si')) #> '{rows,0,party}' <> 'null', x.customer, x.u || ': the customer''s name');
    return next is(tests.sl(r, x.u, jsonb_build_object('source_id', r -> 'pi')) #> '{rows,0,party}' <> 'null', x.supplier, x.u || ': the supplier''s name');
    s := tests.sl(r, x.u, jsonb_build_object('source_id', r -> 'sh', 'source_type', 'pos_shift')) #> '{rows,0,shift}';
    return next is(jsonb_build_array(s ? 'opened_at', s ? 'closed_at', s ? 'cashier_id', s ->> 'terminal_code'), jsonb_build_array(x.shift, x.shift, x.shift, 'MAIN1'), x.u || ': the shift''s times and cashier');
  end loop;
  -- a delivery note names who took the goods (T012): a person's name, given to whom the customer's is; the note's and the invoice's numbers are given to all
  d := (tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 100)), jsonb_build_array(tests.sinv_p('cash', 100)), '{"delivery_mode":"later"}')) ->> 'id')::uuid;
  perform tests.sinv_post(r, 'user', d);
  s := jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', d, 'warehouse_id', r -> 'w', 'receiver_name', 'SECRET RECEIVER', 'notes', 'SECRET NOTE',
          'lines', jsonb_build_array(jsonb_build_object('invoice_line_id', tests.sret_lid(d, 1), 'qty', 1)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := (public.delivery_note_post(c, s) ->> 'id')::uuid;
  perform tests.as_postgres();
  for x in select * from (values ('user', true), ('mgr_u', true), ('km_u', true), ('ac_u', true), ('cash_u', true), ('hr_u', false)) t(u, named) loop
    v := tests.sl(r, x.u, jsonb_build_object('source_id', d)) #> '{rows,0}';
    return next is(v #>> '{note,receiver_name}', case when x.named then 'SECRET RECEIVER' end, x.u || ': who took the goods');
    return next is((select string_agg(k, ',' order by k) from jsonb_object_keys(v -> 'note') k), 'id,invoice_id,invoice_number,kind,number' || case when x.named then ',receiver_name' else '' end, x.u || ': what is said of the note');
    return next ok(v::text !~ 'SECRET NOTE', x.u || ': its text is in no slip');
  end loop;
  -- the other warehouse of a transfer is no person's name: hr sees it as anyone does
  return next is(tests.sl(r, 'hr_u', jsonb_build_object('source_id', r -> 'tr2')) #>> '{rows,0,party,kind}', 'warehouse', 'a transfer''s other warehouse is not guarded');
  -- a customer renamed after the sale: the slip keeps the invoice's name, and does not set today's English name beside it
  perform tests.as_postgres();
  update public.customers set name_en = 'Walk-in' where company_id = c and id = (select customer_id from public.sales_invoices where id = tests.tr_k(r, 'si'));
  v := tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'si')) #> '{rows,0,party}';
  return next is(v ->> 'name_en', 'Walk-in', 'the same customer: both names');
  update public.customers set name = 'اسم آخر', name_en = 'Another' where company_id = c and id = (select customer_id from public.sales_invoices where id = tests.tr_k(r, 'si'));
  return next is(tests.sl(r, 'user', jsonb_build_object('source_id', r -> 'si')) #> '{rows,0,party}', v || '{"name_en": null}', 'renamed: the name of the invoice alone');
end $$;

-- ------------------------------------------------------------------ 09 the slip of a cancelled document (review M3); a page's place out of range (L4)
create or replace function tests.test_sl_09_cancelled()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sl_world('sl09@x.test'); v jsonb := tests.sl(r, 'user', '{"limit":500}');
begin
  return next is((select string_agg(k || ' ' || (e ->> 'direction') || case when (e ->> 'reversal')::boolean then ' r' else '' end, ', ' order by k, e ->> 'direction')
                    from jsonb_array_elements(v -> 'rows') e join unnest(array['sic', 'pic', 'tr3', 'wo', 'wor', 'op', 'op2', 'si', 'pi', 'p3']) k on r ->> k = e ->> 'source_id' where (e ->> 'cancelled')::boolean),
                 'op in, pic in, sic out, tr3 out, wo out', 'the first slip of each document that was cancelled, reversed or undone; never the one that undid it');
  return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') e where jsonb_typeof(e -> 'cancelled') <> 'boolean'), 0, 'said on every row');
  v := tests.sl(r, 'user', jsonb_build_object('shift_id', r -> 'sh', 'direction', 'out'));
  return next is((select string_agg(e ->> 'number', ' ') from jsonb_array_elements(v -> 'rows') e where (e ->> 'cancelled')::boolean), 'MAIN1-000003', 'a cancelled sale of a shift is marked among its sales');
  return next is((select string_agg(distinct tests.sl_err(r, 'user', f || jsonb_build_object('after', jsonb_build_object('at', t, 'key', 'x'))) #>> '{detail,errors,0,field}', ' ')
                    from unnest(array['294276-12-31T23:59:59.999999Z', 'infinity', '-infinity', '4713-01-01 BC']) t, (values ('{}'::jsonb), ('{"number":"1"}')) y(f)), 'after', 'a page''s place out of range is refused, never an error of the database');
end $$;
