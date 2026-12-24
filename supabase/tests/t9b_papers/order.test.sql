-- T009 PR B (migration 20270123000018): the customs code and the load on a purchase order's link and paper. Fixtures: tests.po_new / po_new_order,
-- tests.dvw / dvw_link (document_view), tests.t9b (t9b_items).

create or replace function tests.test_t9b_17_order_paper()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('t9b17@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); po uuid; v jsonb; before jsonb;
  function_keys text[] := array['weight_kg', 'weight_partial', 'volume_m3', 'volume_partial'];
begin
  po := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 3), tests.po_l(tests.tr_k(r, 'bi'), 2) || jsonb_build_object('unit_id', r -> 'carton'))) ->> 'id')::uuid;
  before := tests.dvw(c, u, 'purchase_order', po) -> 'ok';
  return next is((before -> 'document') ?| function_keys or (before -> 'lines' -> 0) ? 'hs_code', false, 'no field set: the order as it was');
  perform tests.t9b(r, 'user', 'a', '{"weight_kg":0.1255,"hs_code":"847130"}');
  v := tests.dvw(c, u, 'purchase_order', po) -> 'ok';
  return next is(v -> 'document', (before -> 'document') || '{"weight_kg":0.3765,"weight_partial":true}', 'one item has a weight: 3 x 0.1255, said to be partial; no volume');
  return next is(v -> 'lines', before -> 'lines', 'the supplier is not marked imported: no customs code');
  perform tests.t9b(r, 'user', 'bi', '{"weight_kg":2,"volume_m3":0.000001}');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'supplier_kind', 'imported'));
  v := tests.dvw_link(c, u, 'purchase_order', po) -> 'ok';
  return next is(v -> 'document', (before -> 'document') || '{"weight_kg":48.3765,"weight_partial":false,"volume_m3":0.000024,"volume_partial":true}', 'cartons of 12 counted in pieces: 2 x 12 x 2 kg more; the volume of one line');
  return next is(jsonb_build_array(v #> '{lines,0,hs_code}', (v #> '{lines,1}') ? 'hs_code'), '["847130", false]'::jsonb, 'an imported supplier''s order names the code, of the item that has one');
  return next is((select jsonb_agg(x - 'hs_code') from jsonb_array_elements(v -> 'lines') x), before -> 'lines', '... and nothing else of the lines');
  return next is(v, tests.dvw(c, u, 'purchase_order', po) -> 'ok', 'the link and the member read one answer');
  return next ok(v::text !~ 'cost|price|reorder|min_sale|preferred', 'no cost, no price, none of the other fields');
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'supplier_kind', 'local'));
  return next is(tests.dvw(c, u, 'purchase_order', po) #> '{ok,lines}', before -> 'lines', 'a local supplier: no code');
end $$;
