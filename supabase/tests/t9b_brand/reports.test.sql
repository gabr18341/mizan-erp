-- T009 PR B (migration 20270123000017): the brand in each of the eight stock reports, over rows of two brands in every one of them (../t9b_stock holds the wrong values and
-- the figures without it). Fixtures: tests.ir_* and tests.ad_* (inventory), tests.t9b (t9b_items).

create or replace function tests.test_t9b_20_brand_rows()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ir_new('t9b20@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); t uuid := tests.tr_k(r, 't');
  x uuid; k text; v jsonb; w jsonb; whole jsonb; road numeric; roada numeric; q uuid;
begin
  perform tests.t9b(r, 'user', 'a', '{"brand":"كنار","min_stock":500}'); perform tests.t9b(r, 'user', 'bi', '{"brand":"النيل","min_stock":500}'); perform tests.t9b(r, 'user', 't', '{"brand":"النيل"}');
  -- a second item of the first brand with a batch that expires, so that both brands are in the expiry report
  q := (tests.t9b(r, 'user', null, tests.inv_item('T2', tests.tr_k(r, 'piece'), '{"brand":"كنار","track_batches":true}')) ->> 'id')::uuid;
  perform tests.tr_stock(r || jsonb_build_object('q', q), 'w', 'q', 4, 3, tests.stk_batch(c, q, 'Q1', tests.jv_today() + 9));
  perform tests.as_postgres();
  insert into public.item_warehouse_settings (company_id, item_id, warehouse_id, min_stock) values (c, a, tests.tr_k(r, 'wb'), 100), (c, bi, tests.tr_k(r, 'w'), 100);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w2'), a, -2); perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w2'), bi, -3);
  perform tests.ad_do(r, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(a, tests.tr_k(r, 'piece'), 1), tests.ad_l(bi, tests.tr_k(r, 'piece'), 1))));
  x := tests.cn_start(r, 'km_u');
  perform tests.cn_rec(r, 'km_u', x, jsonb_build_array(tests.cn_l(a, 3), tests.cn_l(bi, 4)));
  perform tests.as_user(tests.tr_k(r, 'km_u')); perform public.stock_count_submit(c, x);
  perform tests.as_user(tests.tr_k(r, 'mgr_u')); perform public.stock_count_post(c, x);
  perform public.stock_transfer_send(c, tests.tr_draft(r, 'km_u', 'w', 'wb', jsonb_build_array(tests.tr_line(a, tests.tr_k(r, 'piece'), 1), tests.tr_line(bi, tests.tr_k(r, 'piece'), 2))));
  foreach k in array array['report_stock_balances', 'report_stock_valuation', 'report_low_stock', 'report_expiry', 'report_negative_stock', 'report_slow_moving', 'report_count_differences', 'report_write_offs'] loop
    whole := tests.ir_call(u, c, k) -> 'rows';
    v := tests.ir_call(u, c, k, '{"brand":"كنار"}') -> 'rows';
    w := tests.ir_call(u, c, k, '{"brand":"النيل"}') -> 'rows';
    return next ok(jsonb_array_length(v) > 0 and jsonb_array_length(w) > 0, k || ': rows of both brands');
    return next is(v, (select jsonb_agg(e order by o) from jsonb_array_elements(whole) with ordinality z(e, o) where e ->> 'code' in ('A1', 'T2')), '... a brand''s rows are its rows of the whole report');
    return next is(w, (select jsonb_agg(e order by o) from jsonb_array_elements(whole) with ordinality z(e, o) where e ->> 'code' in ('B1', 'T1')), '... the other''s too');
  end loop;
  v := tests.ir_call(u, c, 'report_low_stock', '{"brand":"كنار"}');
  return next is(tests.ir_rows(v, array['code', 'level', 'warehouse_code']), 'A1|item|~,A1|warehouse|WB', 'low stock: the company''s minimum and the warehouse''s');
  road := (tests.ir_call(u, c, 'report_stock_valuation') #>> '{totals,in_transit_value}')::numeric;
  roada := (tests.ir_call(u, c, 'report_stock_valuation', '{"brand":"كنار"}') #>> '{totals,in_transit_value}')::numeric;
  perform tests.as_postgres();
  return next is(roada, (select sum(l.cost_amount) from public.stock_transfer_line_costs l join public.stock_transfer_lines s on s.id = l.line_id where l.company_id = c and s.item_id = a), 'the valuation: what is on the road, of the brand alone');
  return next ok(roada > 0 and road > roada, '... and not of the others');
end $$;
