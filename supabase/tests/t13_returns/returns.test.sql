-- T013 PR 1: a return of a purchase takes the goods from where its lines went in (purchase_return_post, migration 20270130000002).
--   rcr_01 lines of the second warehouse leave it though no warehouse is sent; lines of two in one return: ref 45, nothing written; a warehouse sent is taken as before
--   rcr_02 an invoice whose lines all follow its header, an invoice from before the column, a price credit: as before
-- The purchase is tests.rcp_two (papers.test.sql): x 10 at 100 in W, x 5 at 130 and y 3 at 50 in W2, carriage 180: average of x 121, of y 55.

create or replace function tests.rcr_l(p_invoice uuid, p_no int, p_qty numeric)
returns jsonb language sql stable as $$ select jsonb_build_object('original_line_id', tests.rcp_line(p_invoice, p_no), 'qty', p_qty) $$;

create or replace function tests.test_rcr_01_from_its_own_warehouse()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcr01@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid; p jsonb; q jsonb; l1 jsonb; l2 jsonb; l3 jsonb; req uuid := gen_random_uuid(); fp text;
begin
  v := (tests.pin_posted(r, tests.rcp_two(r)) ->> 'id')::uuid;
  perform tests.as_postgres();
  l1 := tests.rcr_l(v, 1, 1); l2 := tests.rcr_l(v, 2, 2); l3 := tests.rcr_l(v, 3, 1);
  fp := tests.po_fp(c)::text;
  return next is(tests.prt_err(r, 'user', jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(l1, l2)), req),
                 '{"code": "VALIDATION_FAILED", "detail": {"errors": [{"field": "warehouse_id", "code": "required"}]}}'::jsonb, 'ref 45: goods of two warehouses in one return');
  perform tests.as_postgres();
  return next is((tests.po_fp(c)::text, (select count(*)::int from public.purchase_returns where company_id = c)), (fp, 0), 'nothing was written');
  q := jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(l2, l3));
  p := tests.prt_post(r, 'user', q, req);
  perform tests.as_postgres();
  return next is(p ->> 'warehouse_id', r ->> 'w2', 'two lines of the second warehouse, none sent: the return is of that warehouse');
  return next is((tests.rcp_stock(r, 'w'), tests.rcp_stock(r, 'w2')), ('X1:10'::text, 'X1:3 Y1:2'::text), '... and its goods left it');
  -- 2 x 121 + 55 = 297 off the stock; the supplier takes 2 x 130 + 50 = 310 off his account; 13 to the cost of sales
  return next is(tests.prt_entry(c, 'purchase_return', (p ->> 'id')::uuid), '2111:310.00:0.00,1141:0.00:297.00,5111:0.00:13.00', 'the entry is as for any return');
  return next is(tests.prt_post(r, 'user', q, req) - 'replayed', p - 'replayed', 'the same request again: the same return');
  p := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(l1)));
  perform tests.as_postgres();
  return next is((p ->> 'warehouse_id', tests.rcp_stock(r, 'w'), tests.rcp_stock(r, 'w2')), (r ->> 'w', 'X1:9'::text, 'X1:3 Y1:2'::text), 'the line of the first warehouse from the first');
  -- one named: taken as it always was, also for goods that went elsewhere (they may have been transferred)
  p := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', v, 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(l1, tests.rcr_l(v, 2, 1))));
  perform tests.as_postgres();
  return next is((p ->> 'warehouse_id', tests.rcp_stock(r, 'w'), tests.rcp_stock(r, 'w2')), (r ->> 'w', 'X1:7'::text, 'X1:3 Y1:2'::text), 'a warehouse sent is the one the goods leave');
  return next is(tests.prt_err(r, 'user', jsonb_build_object('invoice_id', v, 'warehouse_id', r ->> 'wb', 'lines', jsonb_build_array(l1))) #> '{detail,errors}', '[{"field": "warehouse_id", "code": "branch_mismatch"}]'::jsonb, 'of the invoice''s branch only');
  -- a batch is looked for where it is
  return next is(tests.prt_err(r, 'user', jsonb_build_object('invoice_id', v, 'warehouse_id', r ->> 'w', 'lines', jsonb_build_array(l3))) ->> 'code', 'INSUFFICIENT_BATCH_QTY', 'the batch is not in the other warehouse');
  return next is(tests.prt_err(r, 'user', jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(tests.rcr_l(v, 2, 3)))) #>> '{detail,errors,0,code}', 'exceeds_invoiced', 'what may go back is counted per line, whatever the warehouse: 5 - 2 - 1 = 2');
  return query select * from tests.prt_ties(c, 'returns: ');
end $$;

create or replace function tests.test_rcr_02_as_before()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcr02@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; p jsonb;
begin
  v := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 4, 10), tests.pin_l(x, 6, 10)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  p := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(tests.rcr_l(v, 1, 1), tests.rcr_l(v, 2, 1))));
  perform tests.as_postgres();
  return next is((p ->> 'warehouse_id', tests.rcp_stock(r, 'w')), (r ->> 'w', 'X1:8'::text), 'every line follows the invoice: its warehouse');
  update public.purchase_invoice_lines set warehouse_id = null where invoice_id = v;
  p := tests.prt_post(r, 'user', jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(tests.rcr_l(v, 1, 1), tests.rcr_l(v, 2, 1))));
  perform tests.as_postgres();
  return next is((p ->> 'warehouse_id', tests.rcp_stock(r, 'w')), (r ->> 'w', 'X1:6'::text), 'an invoice from before the column: its warehouse');
  return next is(tests.prt_err(r, 'user', jsonb_build_object('invoice_id', v, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', gen_random_uuid(), 'qty', 1)))) #> '{detail,errors}',
                 '[{"line": 1, "field": "original_line_id", "code": "not_found"}]'::jsonb, 'a line that is not the invoice''s says so');
  v := (tests.pin_posted(r, tests.rcp_two(r)) ->> 'id')::uuid;
  p := tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', v, 'amount', 90));
  return next is((p ->> 'warehouse_id', (p ->> 'total')::numeric), (null::text, 90::numeric), 'a price credit has no warehouse, whatever the lines'' are');
  return next is(tests.prt_err(r, 'user', jsonb_build_object('kind', 'goods', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(jsonb_build_object('item_id', x, 'qty', 1, 'unit_cost', 5)))) #> '{detail,errors}',
                 '[{"field": "warehouse_id", "code": "required"}]'::jsonb, 'without an invoice the warehouse is asked for as before');
  return query select * from tests.prt_ties(c, 'as before: ');
end $$;
