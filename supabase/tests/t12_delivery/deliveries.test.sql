-- T012 files 6 and 7: the documents. The worked examples of the design with their exact numbers, then the rules.
--   dld_01 the spec's example (§5) and on: later invoice, purchase, deliveries, a reversed note, the rest cancelled, a return
--   dld_02 sold below zero, thirds of a cent, every event; everything undone leaves cost of sales at 0
--   dld_03 batches chosen at the delivery, a count below what is reserved, an immediate sale beside it
--   dld_04 the rest of a sale below zero cancelled after a receipt covered it: the real cost (owner's question Q1)
--   dld_05 dates and periods
--   dld_06 who may, and what the storekeeper is told
--   dld_07 repeats, refusals, the remaining quantity, batches
--   dld_08 a warehouse for each line: moves, notes, cancel, return, quote, the branch
--   dld_09 a note with returns is not reversed; an invoice with deliveries is not cancelled; everything cancelled
--   dld_10 the return of an IMMEDIATE sale below zero with a reservation between (the replay reads both ledgers)
--   dld_11 the report, the form, the slips; strict stock; the profit report
-- Helpers: tests.sinv_* (sales), sret_* (sales_returns), tr_* / stk_* / cn_* (inventory), prt_* (purchases_returns), dle_* (engine.test.sql).

create or replace function tests.dld_new(p_email text, p_negative boolean default true)
returns jsonb language plpgsql as $$
declare r jsonb := tests.sinv_new(p_email); c uuid := tests.tr_k(r, 'company');
begin
  perform tests.stk_neg_off(c, p_negative::text);
  -- the items of the examples start empty: A1 and B1 of the fixture are sold out
  perform tests.as_user(tests.tr_k(r, 'user'));
  r := r || jsonb_build_object('x', tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'X1'), 'y', tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'Y1', true));
  perform tests.as_postgres();
  return r;
end $$;
-- a posted invoice, all on credit: [[item key, qty, price, {extra}?], ..]; {extra} of the invoice, delivered later unless it says otherwise
create or replace function tests.dld_sell(r jsonb, p_lines jsonb, p_extra jsonb default '{}'::jsonb, p_user text default 'user')
returns jsonb language plpgsql as $$
declare v_total numeric := (select sum((l ->> 1)::numeric * (l ->> 2)::numeric) from jsonb_array_elements(p_lines) l); d uuid; v jsonb;
begin
  d := tests.sinv_draft(r, p_user, tests.sinv_pl(r, (select jsonb_agg(tests.sinv_l(tests.tr_k(r, l ->> 0), (l ->> 1)::numeric, (l ->> 2)::numeric, coalesce(l -> 3, '{}'::jsonb)) order by n) from jsonb_array_elements(p_lines) with ordinality t(l, n)),
         jsonb_build_array(tests.sinv_p('credit', v_total)), jsonb_build_object('customer_id', r ->> 'cc', 'delivery_mode', 'later') || p_extra));
  v := tests.sinv_post(r, p_user, d);
  perform tests.as_postgres();
  return v;
end $$;
-- the payload of a note: [[line number, qty, batches?], ..]
create or replace function tests.dld_pl(r jsonb, p_inv uuid, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  return jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', p_inv, 'warehouse_id', r ->> 'w', 'lines', (
    select jsonb_agg(jsonb_build_object('invoice_line_id', tests.sret_lid(p_inv, (l ->> 0)::int), 'qty', l -> 1) || case when jsonb_array_length(l) > 2 then jsonb_build_object('batches', l -> 2) else '{}'::jsonb end order by n)
      from jsonb_array_elements(p_lines) with ordinality t(l, n))) || p_extra;
end $$;
create or replace function tests.dld_note(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.delivery_note_post(tests.tr_k(r, 'company'), p_payload);
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.dld_nerr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := tests.inv_err(format('select public.delivery_note_post(%L, %L::jsonb)', tests.tr_k(r, 'company'), p_payload));
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.dld_rev(r jsonb, p_user text, p_note uuid, p_req uuid default gen_random_uuid())
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.delivery_note_reverse(tests.tr_k(r, 'company'), p_note, 'خطأ', p_req);
  perform tests.as_postgres();
  return v;
end $$;
-- a return on the customer's balance: [[line number, qty, price], ..]; p_und: the rest cancelled
create or replace function tests.dld_ret(r jsonb, p_inv uuid, p_lines jsonb, p_und boolean default false, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  v := tests.sret_post(r, 'user', tests.sret_pl(p_inv, (select jsonb_agg(tests.sret_l(tests.sret_lid(p_inv, (l ->> 0)::int), (l ->> 1)::numeric) order by n) from jsonb_array_elements(p_lines) with ordinality t(l, n)),
         jsonb_build_array(tests.sinv_p('credit', (select sum((l ->> 1)::numeric * (l ->> 2)::numeric) from jsonb_array_elements(p_lines) l))),
         case when p_und then '{"undelivered":true}'::jsonb else '{}'::jsonb end || p_extra));
  perform tests.as_postgres();
  return v;
end $$;
create or replace function tests.dld_bal(r jsonb, p_key text)
returns numeric language plpgsql stable as $$ begin return trim_scale(tests.stk_key_balance(tests.tr_k(r, 'company'), p_key)); end $$;
-- «physical/reserved/available A=average 1141 1143 V 5111» of the item, the accounts as they moved since the baseline kept in r (dld_base)
create or replace function tests.dld_st(r jsonb, p_item text)
returns text language plpgsql stable as $$
declare c uuid := tests.tr_k(r, 'company'); i uuid := tests.tr_k(r, p_item); p numeric; s numeric;
begin
  p := (select coalesce(sum(qty), 0) from public.stock_balances where company_id = c and item_id = i);
  s := (select coalesce(sum(qty), 0) from public.stock_reserved where company_id = c and item_id = i);
  return trim_scale(p) || '/' || trim_scale(s) || '/' || trim_scale(p - s) || ' A=' || (select trim_scale(avg_cost_base) from public.item_costs where item_id = i)
    || ' 1141=' || trim_scale(tests.stk_key_balance(c, 'inventory') - (r ->> 'i0')::numeric) || ' 1143=' || trim_scale(- tests.stk_key_balance(c, 'inventory_undelivered'))
    || ' V=' || (select trim_scale(stock_value_base) from public.item_costs where item_id = i) || ' 5111=' || trim_scale(tests.stk_key_balance(c, 'cogs') - (r ->> 'c0')::numeric);
end $$;
create or replace function tests.dld_base(r jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return r || jsonb_build_object('i0', tests.stk_key_balance(tests.tr_k(r, 'company'), 'inventory'), 'c0', tests.stk_key_balance(tests.tr_k(r, 'company'), 'cogs'));
end $$;
-- the invariants of the design §2.5 over the whole company
create or replace function tests.dld_ties(r jsonb, p_label text)
returns setof text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company');
begin
  perform tests.as_postgres();
  return next is(tests.stk_ledger(c), tests.stk_value(c), p_label || ': 1141 - 1143 = the value of the available');
  return next is(- tests.stk_key_balance(c, 'inventory_undelivered'), (select coalesce(sum(reserved_value), 0) from public.sales_line_reservation_costs where company_id = c), p_label || ': 1143 = the cost of what is reserved');
  return next is((select coalesce(sum(debit - credit), 0) from public.journal_lines where company_id = c), 0::numeric, p_label || ': the trial balance');
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.id = l.account_id where l.company_id = c and a.system_key = 'interbranch'), 0, p_label || ': no inter-branch line');
end $$;

create or replace function tests.test_dld_01_spec_example()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld1@x.test', false); c uuid := tests.tr_k(r, 'company'); o jsonb; inv uuid; n1 jsonb; n2 jsonb; k jsonb; v jsonb;
begin
  r := tests.dld_base(r);
  perform tests.tr_stock(r, 'w', 'x', 50, 100);
  return next is(tests.dld_st(r, 'x'), '50/0/50 A=100 1141=5000 1143=0 V=5000 5111=0', 'fifty at 100');
  o := tests.dld_sell(r, '[["x",20,150]]'); inv := (o ->> 'id')::uuid;
  return next is(tests.sinv_lines((o ->> 'journal_entry_id')::uuid), 'ar:D:3000 sales:C:3000', '1. the customer owes 3,000 at once');
  return next is(tests.sinv_lines((o ->> 'cogs_entry_id')::uuid), 'cogs:D:2000 inventory_undelivered:C:2000', 'the cost of sales against 1143');
  return next is(tests.dld_st(r, 'x'), '50/20/30 A=100 1141=5000 1143=2000 V=3000 5111=2000', 'the goods stay, reserved');
  return next is((o ->> 'delivery_mode') || ' ' || (o ->> 'delivery_status') || ' ' || (o -> 'delivery_notes'), 'later none []', 'not delivered, no note');
  perform tests.tr_stock(r, 'w', 'x', 30, 130);
  return next is(tests.dld_st(r, 'x'), '80/20/60 A=115 1141=8900 1143=2000 V=6900 5111=2000', '2. thirty at 130: the average of the available is 115');
  n1 := tests.dld_note(r, 'km_u', tests.dld_pl(r, inv, '[[1,10]]'));
  return next is(tests.sinv_lines(tests.sinv_entry(c, (n1 ->> 'id')::uuid, 'delivery_note')), 'inventory:C:1000 inventory_undelivered:D:1000', '3. ten delivered at the invoice''s 100, not at 115');
  return next is(tests.dld_st(r, 'x'), '70/10/60 A=115 1141=7900 1143=1000 V=6900 5111=2000', '7,900 - 1,000 = 6,900 = 60 x 115');
  return next ok(n1 ->> 'number' ~ '^DN-[A-Z0-9]+-000001$' and n1 ->> 'delivery_status' = 'partial', 'the first note of the branch: ' || (n1 ->> 'number'));
  return next is(n1 #> '{lines,0,remaining}', '10'::jsonb, 'ten left');
  return next is((select status || ' ' || trim_scale(delivered_qty) || '/' || trim_scale(sold_qty) from public.sales_invoice_deliveries where invoice_id = inv), 'partial 10/20', 'the invoice: 10 of 20');
  return query select * from tests.dld_ties(r, 'step 3');
  n2 := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,4]]'));
  return next is(tests.dld_st(r, 'x'), '66/6/60 A=115 1141=7500 1143=600 V=6900 5111=2000', '4. four more');
  k := tests.dld_rev(r, 'user', (n2 ->> 'id')::uuid);
  return next is(tests.dld_st(r, 'x'), '70/10/60 A=115 1141=7900 1143=1000 V=6900 5111=2000', '5. that note reversed: as before it');
  return next is((select e.status from public.journal_entries e join public.delivery_notes n on n.journal_entry_id = e.id where n.id = (n2 ->> 'id')::uuid), 'reversed', 'and its entry');
  v := tests.dld_ret(r, inv, '[[1,10,150]]', true);
  return next is(tests.sinv_lines((v ->> 'journal_entry_id')::uuid), 'ar:C:1500 sales_returns:D:1500', '6. the rest cancelled: the customer owes 1,500 less');
  return next is(tests.sinv_lines(tests.sinv_entry(c, (v ->> 'id')::uuid, 'sales_return_cogs')), 'cogs:C:1000 inventory_undelivered:D:1000', 'the cost back from 1143');
  return next is(private.document_view_build(c, 'sales_return', (v ->> 'id')::uuid) #>> '{document,undelivered}', 'true', 'its paper says that nothing was delivered');
  return next is(tests.dld_st(r, 'x'), '70/0/70 A=112.8571428571 1141=7900 1143=0 V=7900 5111=1000', 'nothing reserved');
  return next is((select count(*)::int from public.stock_moves where source_type = 'sales_return' and source_id = (v ->> 'id')::uuid), 0, 'no goods moved');
  return next is((select status || ' ' || trim_scale(delivered_qty) || '+' || trim_scale(cancelled_qty) || '/' || trim_scale(sold_qty) from public.sales_invoice_deliveries where invoice_id = inv), 'done 10+10/20', 'the invoice owes no goods');
  v := tests.dld_ret(r, inv, '[[1,3,150]]');
  return next is(tests.sinv_lines(tests.sinv_entry(c, (v ->> 'id')::uuid, 'sales_return_cogs')), 'cogs:C:300 inventory:D:300', '7. three of the delivered come back');
  return next is(tests.dld_st(r, 'x'), '73/0/73 A=112.3287671233 1141=8200 1143=0 V=8200 5111=700', 'seven sold: a cost of 700');
  return next is(tests.dld_bal(r, 'sales') + tests.dld_bal(r, 'sales_returns'), -1050::numeric, 'and sales of 1,050');
  return next is(tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv), 8)), jsonb_build_array(tests.sinv_p('credit', 1200)))) #> '{detail,errors,0}',
    '{"line":1,"field":"qty","code":"exceeds_returnable","sold":20,"delivered":10,"returned":3,"returnable":7}'::jsonb, 'no more comes back than was delivered');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_02_below_zero()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld2@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; inv uuid; n1 jsonb; v jsonb;
begin
  r := tests.dld_base(r);
  perform tests.tr_stock(r, 'w', 'x', 3, 33.3333333333);
  o := tests.dld_sell(r, '[["x",5,50]]'); inv := (o ->> 'id')::uuid;
  return next is(o #> '{warnings,0,detail,balance}', '-2'::jsonb, '1. sold with the warning: two short');
  return next is(tests.dld_st(r, 'x'), '3/5/-2 A=33.3333333333 1141=100 1143=166.67 V=-66.67 5111=166.67', 'cost 166.67');
  perform tests.tr_stock(r, 'w', 'x', 4, 40);
  return next is(tests.dld_st(r, 'x'), '7/5/2 A=40 1141=246.67 1143=166.67 V=80 5111=180', '2. four at 40: 13.33 of difference');
  n1 := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,2]]'));
  return next is(tests.dld_st(r, 'x'), '5/3/2 A=40 1141=180 1143=100 V=80 5111=180', '3. two: 66.67');
  perform tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,1]]'));
  return next is(tests.dld_st(r, 'x'), '4/2/2 A=40 1141=146.67 1143=66.67 V=80 5111=180', '4. one: 33.33');
  perform tests.dld_rev(r, 'user', (n1 ->> 'id')::uuid);
  return next is(tests.dld_st(r, 'x'), '6/4/2 A=40 1141=213.34 1143=133.34 V=80 5111=180', '5. the first note reversed');
  perform tests.dld_ret(r, inv, '[[1,2,50]]', true);
  return next is(tests.dld_st(r, 'x'), '6/2/4 A=36.6675 1141=213.34 1143=66.67 V=146.67 5111=113.33', '6. two of the rest cancelled');
  perform tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,2]]'));
  return next is(tests.dld_st(r, 'x'), '4/0/4 A=36.6675 1141=146.67 1143=0 V=146.67 5111=113.33', '7. the last part takes what is left');
  v := tests.dld_ret(r, inv, '[[1,3,50]]');
  return next is(tests.sret_cost(c, (v ->> 'id')::uuid), 113.33, '8. the three come back: 33.33 and two at 40');
  return next is(tests.dld_st(r, 'x'), '7/0/7 A=37.1428571429 1141=260 1143=0 V=260 5111=0', 'nothing sold: no cost of sales, seven units worth 260');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_03_batches_and_count()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.dld_new('dld3@x.test'); c uuid := tests.tr_k(r, 'company'); y uuid := tests.tr_k(r, 'y'); w uuid := tests.tr_k(r, 'w'); b1 uuid; b2 uuid; b3 uuid; o jsonb; inv uuid; n jsonb; v jsonb; k uuid;
begin
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'B1', tests.dd_today() + 30) returning id into b1;
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'B2', tests.dd_today() + 60) returning id into b2;
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'B3', tests.dd_today() + 90) returning id into b3;
  r := tests.dld_base(r);
  perform tests.tr_stock(r, 'w', 'y', 10, 12.5, b1); perform tests.tr_stock(r, 'w', 'y', 10, 12.5, b2);
  return next is(tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(y, 1, 20, jsonb_build_object('batch_id', b1))), null, '{"delivery_mode":"later"}')) #> '{detail,errors}',
    '[{"line":1,"field":"batch_id","code":"later_delivery"}]'::jsonb, 'no batch on a later invoice');
  o := tests.dld_sell(r, '[["y",20,20]]'); inv := (o ->> 'id')::uuid;
  return next is(tests.dld_st(r, 'y'), '20/20/0 A=12.5 1141=250 1143=250 V=0 5111=250', '1. all of it sold, no batch named');
  return next is((select count(*)::int from public.sales_invoice_line_batches where invoice_id = inv), 0, 'none kept');
  perform tests.as_user(tests.tr_k(r, 'user'));
  k := (public.stock_count_start(c, w, jsonb_build_object('item_ids', jsonb_build_array(y))) ->> 'id')::uuid;
  perform public.stock_count_record(c, k, jsonb_build_array(jsonb_build_object('item_id', y, 'batch_id', b1, 'counted_qty', 8), jsonb_build_object('item_id', y, 'batch_id', b2, 'counted_qty', 10)));
  perform public.stock_count_submit(c, k);
  v := public.stock_count_post(c, k);
  perform tests.as_postgres();
  return next is((select x -> 'detail' ->> 'physical' from jsonb_array_elements(v -> 'warnings') x where x ->> 'code' = 'BELOW_RESERVED'), '18', '2. the count finds eighteen and says it');
  return next is(tests.dld_st(r, 'y'), '18/20/-2 A=12.5 1141=225 1143=250 V=-25 5111=250', 'the loss is 25');
  perform tests.tr_stock(r, 'w', 'y', 5, 14, b3);
  return next is(tests.dld_st(r, 'y'), '23/20/3 A=14 1141=292 1143=250 V=42 5111=253', '3. five at 14');
  n := tests.dld_note(r, 'km_u', tests.dld_pl(r, inv, '[[1,12]]'));
  return next is((select string_agg(b.batch_no || ':' || trim_scale(l.base_qty) || ':' || trim_scale(l.remaining_base), ' ' order by l.line_no) from public.delivery_note_lines l join public.batches b on b.id = l.batch_id where l.note_id = (n ->> 'id')::uuid),
    'B1:8:8 B2:4:8', '4. twelve: the earliest expiry first, eight left');
  return next is(tests.dld_st(r, 'y'), '11/8/3 A=14 1141=142 1143=100 V=42 5111=253', '100 + 50 from 1143');
  perform tests.dld_rev(r, 'mgr_u', (n ->> 'id')::uuid);
  return next is(tests.dld_st(r, 'y'), '23/20/3 A=14 1141=292 1143=250 V=42 5111=253', '5. reversed');
  return next is((select string_agg(b.batch_no || ':' || trim_scale(sb.qty), ' ' order by b.batch_no) from public.stock_balances sb join public.batches b on b.id = sb.batch_id where sb.item_id = y), 'B1:8 B2:10 B3:5', 'into its batches');
  perform tests.dld_sell(r, jsonb_build_array(jsonb_build_array('y', 3, 20, jsonb_build_object('batch_id', b3))), '{"delivery_mode":"immediate"}');
  return next is(tests.dld_st(r, 'y'), '20/20/0 A=14 1141=250 1143=250 V=0 5111=295', '6. an immediate sale of the three');
  n := tests.dld_note(r, 'km_u', tests.dld_pl(r, inv, jsonb_build_array(jsonb_build_array(1, 20, jsonb_build_array(
         jsonb_build_object('batch_id', b3, 'qty', 2), jsonb_build_object('batch_id', b1, 'qty', 8), jsonb_build_object('batch_id', b2, 'qty', 10))))));
  return next is(tests.dld_st(r, 'y'), '0/0/0 A=14 1141=0 1143=0 V=0 5111=295', '7. the twenty, from the batches named');
  return next is(n ->> 'delivery_status', 'done', 'delivered');
  -- a return goes back to the batches that were delivered
  v := tests.dld_ret(r, inv, '[[1,9,20]]');
  return next is((select string_agg(b.batch_no || ':' || trim_scale(m.qty) || ':' || trim_scale(k2.cost_amount), ' ' order by b.batch_no) from public.stock_moves m join public.stock_move_costs k2 on k2.move_id = m.id join public.batches b on b.id = m.batch_id
                    where m.source_id = (v ->> 'id')::uuid), 'B1:8:100 B2:1:12.5', 'nine back at the invoice''s cost, the earliest expiry first');
  return next is(tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv), 3, jsonb_build_object('batch_id', b3))), jsonb_build_array(tests.sinv_p('credit', 60)))) #>> '{detail,errors,0,code}',
    'exceeds_returnable', 'two of B3 were delivered, not three');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_04_rest_of_a_sale_below_zero()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld4@x.test'); c uuid := tests.tr_k(r, 'company'); inv uuid; v jsonb;
begin
  r := tests.dld_base(r);
  perform tests.tr_stock(r, 'w', 'x', 3, 33.3333333333);
  inv := (tests.dld_sell(r, '[["x",5,50]]') ->> 'id')::uuid;
  perform tests.tr_stock(r, 'w', 'x', 4, 40);
  v := tests.dld_ret(r, inv, '[[1,5,50]]', true);
  return next is(tests.sinv_lines(tests.sinv_entry(c, (v ->> 'id')::uuid, 'sales_return_cogs')), 'cogs:C:180 inventory:D:13.33 inventory_undelivered:D:166.67', '1143 closes at the invoice''s cost, the difference goes back to inventory');
  return next is(tests.dld_st(r, 'x'), '7/0/7 A=37.1428571429 1141=260 1143=0 V=260 5111=0', 'a sale that never happened leaves no cost');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_05_dates()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.dld_new('dld5@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); d date := tests.dd_today(); o jsonb; inv uuid; n jsonb; e jsonb; p uuid; k uuid; last_m date := date_trunc('month', d)::date - 1;
begin
  perform tests.tr_stock(r, 'w', 'x', 50, 100);
  perform tests.dd_cover(c, last_m - 1);                 -- in January the month before is of a year the company does not have yet
  o := tests.dld_sell(r, '[["x",20,150]]', jsonb_build_object('invoice_date', last_m)); inv := (o ->> 'id')::uuid;
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,1]]', jsonb_build_object('note_date', last_m - 1))) #> '{detail,errors}',
    jsonb_build_array(jsonb_build_object('field', 'note_date', 'code', 'before_invoice', 'invoice_date', last_m)), 'not before its invoice');
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,1]]', jsonb_build_object('note_date', d + 1))) #>> '{detail,errors,0,code}', 'future', 'nor in the future');
  n := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,5]]', jsonb_build_object('note_date', last_m)));
  return next is((select e2.entry_date from public.journal_entries e2 join public.delivery_notes dn on dn.journal_entry_id = e2.id where dn.id = (n ->> 'id')::uuid), last_m, 'a back-dated note is dated so in the books');
  -- the month of the invoice is closed: a delivery of today, and the reversal of the old note today
  select id into p from public.fiscal_periods where company_id = c and start_date <= last_m and end_date >= last_m;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.fiscal_period_close(c, p);
  perform tests.as_postgres();
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,1]]', jsonb_build_object('note_date', last_m))) ->> 'code', 'PERIOD_CLOSED', 'a closed month takes no note');
  return next lives_ok(format('select tests.dld_note(%L::jsonb, ''user'', %L::jsonb)', r, tests.dld_pl(r, inv, '[[1,5]]')), 'today it is delivered, the month of its invoice being closed');
  return next is(tests.dld_rev(r, 'user', (n ->> 'id')::uuid) ->> 'reverse_date', d::text, 'and the old note is reversed today');
  -- a count posted today: no note before it
  o := tests.dld_sell(r, '[["x",4,150]]', jsonb_build_object('invoice_date', d)); inv := (o ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  k := (public.stock_count_start(c, tests.tr_k(r, 'w'), jsonb_build_object('item_ids', jsonb_build_array(x))) ->> 'id')::uuid;
  perform public.stock_count_record(c, k, jsonb_build_array(jsonb_build_object('item_id', x, 'counted_qty', 45)));
  perform public.stock_count_submit(c, k); perform public.stock_count_post(c, k);
  e := tests.sinv_perr(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(x, 1, 150)), jsonb_build_array(tests.sinv_p('cash', 150)), jsonb_build_object('delivery_mode', 'later', 'invoice_date', d - 1))));
  return next is((select string_agg(z ->> 'code', ',') from jsonb_array_elements(e #> '{detail,errors}') z), case when d - 1 <= last_m then 'before_count' else 'before_count' end, 'a later invoice before a posted count is refused, as an immediate one');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_06_permissions()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld6@x.test'); c uuid := tests.tr_k(r, 'company'); inv uuid; v jsonb; e jsonb; n jsonb; acc uuid;
begin
  perform tests.tr_stock(r, 'w', 'x', 50, 100);
  inv := (tests.dld_sell(r, '[["x",20,150]]') ->> 'id')::uuid;
  acc := tests.create_user('dld6acc@x.test'); perform tests.add_member(c, acc, 'accountant', null); r := r || jsonb_build_object('acc_u', acc);
  return next is((select string_agg(role_code, ',' order by role_code collate "C") from public.role_permissions where permission = 'inventory.delivery.post'), 'branch_manager,owner,storekeeper', 'who delivers');
  return next is(tests.dld_nerr(r, 'acc_u', tests.dld_pl(r, inv, '[[1,1]]')), '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"inventory.delivery.post"}}'::jsonb, 'an accountant does not');
  return next is(tests.dld_nerr(r, 'kb_u', tests.dld_pl(r, inv, '[[1,1]]')) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'nor the storekeeper of another branch');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'accountant', 'inventory.delivery.post', true);
  perform tests.as_postgres();
  return next lives_ok(format('select tests.dld_note(%L::jsonb, ''acc_u'', %L::jsonb)', r, tests.dld_pl(r, inv, '[[1,1]]')), 'the owner may let him');
  -- the storekeeper: the goods, no money
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.sales_invoices), 0, 'the storekeeper reads no sales invoice');
  v := public.delivery_load(c, inv);
  return next is(v #> '{warehouses,0,lines,0,remaining}', '19'::jsonb, 'he is told what is left');
  return next is((v ->> 'unpaid')::boolean, true, 'and that something is unpaid');
  return next ok(regexp_replace(v::text, '[0-9a-f]{8}-[0-9a-f-]{27}', '#', 'g') !~ 'price|total|cost|amount|150|3000', 'no price, total or cost');
  n := tests.dld_note(r, 'km_u', tests.dld_pl(r, inv, '[[1,2]]'));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select w from jsonb_array_elements(n -> 'warnings') w where w ->> 'code' = 'INVOICE_UNPAID'), '{"code":"INVOICE_UNPAID","detail":{}}'::jsonb, 'delivering before the payment is allowed and said, without the amount');
  return next is((select count(*)::int from public.delivery_notes), 2, 'he reads the notes');
  return next is((select count(*)::int from public.stock_reservation_move_costs) + (select count(*)::int from public.sales_line_reservation_costs), 0, 'and no cost');
  return next ok(public.report_undelivered_sales(c)::text !~ 'price|total"|cost|amount', 'the report has none either');
  return next ok((select count(*) from public.stock_reserved) > 0, 'what is reserved is no secret');
  return next throws_ok(format($q$insert into public.stock_reserved (company_id, warehouse_id, item_id, qty) values (%L, %L, %L, 1)$q$, c, r ->> 'w', r ->> 'a'), '42501', null, 'nobody writes the tables');
  perform tests.as_postgres();
  n := tests.dld_note(r, 'mgr_u', tests.dld_pl(r, inv, '[[1,2]]'));
  return next is((select w -> 'detail' from jsonb_array_elements(n -> 'warnings') w where w ->> 'code' = 'INVOICE_UNPAID'), '{"amount":3000.00,"currency":"SDG"}'::jsonb, 'the manager is told how much');
  return next is((select count(*)::int from audit.log where company_id = c and coalesce(new_data, '{}'::jsonb)::text like '%reserved_value%'), 0, 'no reserved value in the audit log');
  -- the entries of 1143 are hidden with the cost
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format('select public.delivery_note_reverse(%L, %L, ''x'', null)', c, n ->> 'id'));
  return next is(e #> '{detail,errors,0}', '{"field":"request_id","code":"required"}'::jsonb, 'a reversal has a request id');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format('select public.delivery_note_reverse(%L, %L, ''x'', gen_random_uuid())', c, n ->> 'id')) ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier reverses nothing');
  perform tests.as_anon();
  return next throws_ok(format('select public.delivery_note_post(%L, ''{}'')', c), '42501', null, 'anon: post');
  return next throws_ok(format('select public.report_undelivered_sales(%L)', c), '42501', null, 'anon: report');
  perform tests.as_postgres();
  perform tests.as_user(tests.create_user('dld6s@x.test'));
  return next is(tests.inv_err(format('select public.delivery_load(%L, %L)', c, inv)) ->> 'code', 'NOT_A_MEMBER', 'a stranger');
  perform tests.as_postgres();
end $t$;

create or replace function tests.test_dld_07_repeats_and_refusals()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.dld_new('dld7@x.test'); c uuid := tests.tr_k(r, 'company'); inv uuid; imm uuid; p jsonb; a jsonb; b jsonb; e jsonb; req uuid := gen_random_uuid(); y uuid := tests.tr_k(r, 'y'); b1 uuid;
begin
  insert into public.batches (company_id, item_id, batch_no, expiry_date) values (c, y, 'E1', tests.dd_today() - 1) returning id into b1;
  perform tests.tr_stock(r, 'w', 'x', 50, 100); perform tests.tr_stock(r, 'w', 'y', 9, 10, b1);
  inv := (tests.dld_sell(r, '[["x",20,150],["y",5,10],["bi",2,480]]') ->> 'id')::uuid;
  p := tests.dld_pl(r, inv, '[[1,5]]');
  a := tests.dld_note(r, 'user', p); b := tests.dld_note(r, 'user', p);
  return next is(b - 'replayed' - 'warnings', a - 'warnings', 'the same request again: the same note');
  return next is((b ->> 'replayed') || (select count(*) from public.delivery_notes where invoice_id = inv), 'true1', 'and only one');
  return next is(tests.dld_nerr(r, 'user', p || '{"notes":"x"}') #>> '{detail,errors,0,code}', 'conflict', 'the same request with another payload');
  return next is(tests.dld_nerr(r, 'mgr_u', p) ->> 'code', 'DUPLICATE', 'or by another member');
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,16]]')) #> '{detail,errors,0}', '{"line":1,"field":"qty","code":"exceeds_remaining","sold":20,"delivered":5,"cancelled":0,"remaining":15}'::jsonb, 'never more than is left');
  return next is((select string_agg(z ->> 'code', ',' order by (z ->> 'line')::int) from jsonb_array_elements(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,0],[1,1]]')) #> '{detail,errors}') z), 'invalid,duplicate', 'each bad line');
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[1,1]]', jsonb_build_object('warehouse_id', r ->> 'w2'))) #>> '{detail,errors,0,code}', 'not_in_invoice', 'a warehouse the invoice does not know');
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, jsonb_build_array(jsonb_build_array(1, 2, jsonb_build_array(jsonb_build_object('batch_id', b1, 'qty', 2)))))) #>> '{detail,errors,0,code}', 'not_tracked', 'batches of an item without them');
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, jsonb_build_array(jsonb_build_array(2, 2, jsonb_build_array(jsonb_build_object('batch_id', b1, 'qty', 1)))))) #>> '{detail,errors,0,code}', 'sum_mismatch', 'batches that do not add up');
  -- an expired batch, judged at the delivery
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}' where id = c;
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, jsonb_build_array(jsonb_build_array(2, 2, jsonb_build_array(jsonb_build_object('batch_id', b1, 'qty', 2)))))) ->> 'code', 'EXPIRED_BATCH', 'an expired batch is refused under «block»');
  update public.companies set settings = settings || '{"expired_batch_policy":"warn"}' where id = c;
  return next ok(tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[2,2]]')) -> 'warnings' @> '[{"code":"EXPIRED_BATCH","line":1}]', 'and said under «warn»');
  -- an immediate invoice has no delivery to make
  imm := (tests.dld_sell(r, '[["x",1,150]]', '{"delivery_mode":"immediate"}') ->> 'id')::uuid;
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, imm, '[[1,1]]')) #> '{detail,errors,0}', '{"field":"invoice_id","code":"not_later"}'::jsonb, 'an immediate invoice is delivered');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.delivery_note_reverse(%L, (select id from public.delivery_notes where invoice_id = %L), ''خطأ'', gen_random_uuid())', c, imm));
  return next is(e #> '{detail,errors,0}', '{"field":"note_id","code":"immediate"}'::jsonb, 'and its note is not reversed alone');
  return next is(tests.sret_err(r, 'user', tests.sret_pl(imm, jsonb_build_array(tests.sret_l(tests.sret_lid(imm), 1)), jsonb_build_array(tests.sinv_p('credit', 150)), '{"undelivered":true}')) #>> '{detail,errors,0,code}', 'not_later', 'nor has it a rest');
  return next is(tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv), 16)), jsonb_build_array(tests.sinv_p('credit', 2400)), '{"undelivered":true}')) #> '{detail,errors,0}',
    '{"line":1,"field":"qty","code":"exceeds_undelivered","sold":20,"delivered":5,"remaining":15}'::jsonb, 'only what is left is cancelled');
  -- a reversal repeated
  a := tests.dld_rev(r, 'user', (a ->> 'id')::uuid, req);
  return next is(tests.dld_rev(r, 'user', (a ->> 'id')::uuid, req) ->> 'replayed', 'true', 'the same reversal again');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format('select public.delivery_note_reverse(%L, %L, ''خطأ'', gen_random_uuid())', c, a ->> 'id')) ->> 'code', 'DOCUMENT_NOT_DRAFT', 'another one is refused');
  return next throws_ok(format('update public.delivery_notes set notes = ''x'' where id = %L', a ->> 'id'), '42501', null, 'no direct write');
  perform tests.as_postgres();
  return next throws_ok(format('update public.delivery_notes set notes = ''x'' where id = %L', a ->> 'id'), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted note never changes');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_08_line_warehouses()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.dld_new('dld8@x.test', false); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); x uuid := tests.tr_k(r, 'x'); o jsonb; inv uuid; v jsonb; q uuid; d uuid; l2 jsonb := jsonb_build_object('warehouse_id', r ->> 'w2');
begin
  perform tests.tr_stock(r, 'w', 'x', 10, 100); perform tests.tr_stock(r, 'w2', 'x', 10, 100);
  return next is(tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(x, 1, 1, jsonb_build_object('warehouse_id', r ->> 'wb'))))) #> '{detail,errors}',
    jsonb_build_array(jsonb_build_object('line', 1, 'field', 'warehouse_id', 'code', 'branch_mismatch', 'warehouse_id', r ->> 'wb')), 'a warehouse of another branch is refused');
  return next is(tests.inv_err(format('select tests.dld_sell(%L::jsonb, %L::jsonb, ''{"delivery_mode":"immediate"}'')', r, jsonb_build_array(jsonb_build_array('x', 11, 150, l2)))) #>> '{detail,warehouse_id}', r ->> 'w2', 'the line''s warehouse is the one judged');
  -- immediate, two warehouses
  o := tests.dld_sell(r, jsonb_build_array('["x",4,150]'::jsonb, jsonb_build_array('x', 7, 150, l2)), '{"delivery_mode":"immediate"}'); inv := (o ->> 'id')::uuid;
  return next is((select string_agg((m.warehouse_id = w)::text || trim_scale(m.qty), ' ' order by m.qty) from public.stock_moves m where m.source_id = inv), 'false-7 true-4', 'each line leaves its own');
  return next is(tests.sinv_lines((o ->> 'cogs_entry_id')::uuid), 'cogs:D:1100 inventory:C:1100', 'one cost entry, straight from inventory');
  return next is((select string_agg(n.kind || ':' || (n.warehouse_id = w)::text || ':' || (select sum(l.base_qty)::int from public.delivery_note_lines l where l.note_id = n.id), ' ' order by n.warehouse_id = w) from public.delivery_notes n where n.invoice_id = inv),
    'immediate:false:7 immediate:true:4', 'a numbered note for each warehouse');
  v := tests.sinv_cancel(r, 'user', inv);
  perform tests.as_postgres();
  return next is((select string_agg(trim_scale(qty)::text, ' ') from public.stock_balances where item_id = x), '10 10', 'cancelled: each warehouse has its goods back');
  return next is((select string_agg(distinct status, ',') from public.delivery_notes where invoice_id = inv), 'reversed', 'and the notes are void');
  -- a later one: a note takes the lines of its warehouse only
  o := tests.dld_sell(r, jsonb_build_array('["x",4,150]'::jsonb, jsonb_build_array('x', 6, 150, l2))); inv := (o ->> 'id')::uuid;
  return next is(tests.dld_nerr(r, 'user', tests.dld_pl(r, inv, '[[2,1]]')) #>> '{detail,errors,0,code}', 'other_warehouse', 'a line of the other warehouse');
  perform tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[2,6]]', l2)); perform tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,4]]'));
  -- a return: each line where it was sold from; or where the line says
  v := tests.dld_ret(r, inv, '[[1,1,150],[2,2,150]]');
  return next is((select string_agg((m.warehouse_id = w)::text || trim_scale(m.qty), ' ' order by m.qty) from public.stock_moves m where m.source_id = (v ->> 'id')::uuid), 'true1 false2', 'back where they came from');
  v := tests.sret_post(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv, 1), 1, l2)), jsonb_build_array(tests.sinv_p('credit', 150))));
  perform tests.as_postgres();
  return next is((select warehouse_id from public.sales_returns where id = (v ->> 'id')::uuid), w2, 'or to the one named, and the document says it');
  return next is(tests.sret_err(r, 'user', tests.sret_pl(inv, jsonb_build_array(tests.sret_l(tests.sret_lid(inv, 1), 1, jsonb_build_object('warehouse_id', r ->> 'wb'))), jsonb_build_array(tests.sinv_p('credit', 150)))) #>> '{detail,errors,0,code}', 'branch_mismatch', 'not to another branch');
  -- the quote carries the line's warehouse
  perform tests.as_user(tests.tr_k(r, 'user'));
  q := (public.sales_quote_save(c, jsonb_build_object('branch_id', r ->> 'main', 'customer_id', r ->> 'cc', 'lines', jsonb_build_array(tests.sinv_l(x, 1, 150), tests.sinv_l(x, 2, 150, l2)))) ->> 'id')::uuid;
  d := public.sales_quote_to_invoice(c, q);
  perform tests.as_postgres();
  return next is((select string_agg((warehouse_id = w2)::text, ' ' order by line_no) from public.sales_invoice_lines where invoice_id = d), 'false true', 'from the quote to the invoice');
  return next is(tests.inv_err(format('select tests.sinv_perr(%L::jsonb, ''user'', %L)', r, d)), null, 'a draft');
  -- a warehouse that a line of a draft names is not stopped
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_invoice_save_draft(c, tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(x, 1, 150))) || jsonb_build_object('id', d, 'expected_updated_at', (select updated_at from public.sales_invoices where id = d)) - 'expected_updated_at');
  perform tests.as_postgres();
  return next is((select warehouse_id from public.sales_invoice_lines where invoice_id = d), w, 'a saved line always has its warehouse');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_09_cancel_and_reverse()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld9@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; inv uuid; n1 jsonb; n2 jsonb; e jsonb;
begin
  r := tests.dld_base(r);
  perform tests.tr_stock(r, 'w', 'x', 50, 100);
  inv := (tests.dld_sell(r, '[["x",20,150]]') ->> 'id')::uuid;
  n1 := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,6]]'));
  return next is(tests.sinv_cerr(r, 'user', inv), '{"code":"IN_USE","detail":{"reason":"has_deliveries"}}'::jsonb, 'an invoice with a delivery is not cancelled');
  perform tests.dld_rev(r, 'user', (n1 ->> 'id')::uuid);
  perform tests.tr_stock(r, 'w', 'x', 30, 130);
  perform tests.sinv_cancel(r, 'user', inv);
  perform tests.as_postgres();
  return next is(tests.dld_st(r, 'x'), '80/0/80 A=111.25 1141=8900 1143=0 V=8900 5111=0', 'its notes reversed, it is: 6,900 + 2,000');
  return next is(tests.sinv_lines((select cogs_reversal_entry_id from public.sales_invoices where id = inv)), 'cogs:C:2000 inventory_undelivered:D:2000', 'the cost entry reversed');
  inv := (tests.dld_sell(r, '[["x",20,150]]') ->> 'id')::uuid;
  n1 := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,6]]')); n2 := tests.dld_note(r, 'user', tests.dld_pl(r, inv, '[[1,4]]'));
  perform tests.dld_ret(r, inv, '[[1,5,150]]');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.delivery_note_reverse(%L, %L, ''خطأ'', gen_random_uuid())', c, n1 ->> 'id'));
  return next is(e, '{"code":"IN_USE","detail":{"reason":"has_returns"}}'::jsonb, 'without the six, the five that came back were never delivered');
  perform tests.as_postgres();
  return next lives_ok(format('select tests.dld_rev(%L::jsonb, ''user'', %L)', r, n2 ->> 'id'), 'without the four they were');
  perform tests.dld_ret(r, inv, '[[1,14,150]]', true);
  return next is(tests.sinv_cerr(r, 'user', inv) #>> '{detail,reason}', 'has_returns', 'once a rest is cancelled the invoice is not');
  return next is(tests.dld_bal(r, 'cogs') - (r ->> 'c0')::numeric, 111.25::numeric, 'one unit sold');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_10_replay_of_an_immediate_sale()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld10@x.test'); c uuid := tests.tr_k(r, 'company'); s1 uuid; l1 uuid; v jsonb;
begin
  r := tests.dld_base(r);
  perform tests.tr_stock(r, 'w', 'x', 2, 10);
  s1 := (tests.dld_sell(r, '[["x",6,50]]', '{"delivery_mode":"immediate"}') ->> 'id')::uuid;      -- four below zero
  l1 := (tests.dld_sell(r, '[["x",5,50]]') ->> 'id')::uuid;                                        -- five more, reserved
  return next is(tests.dld_st(r, 'x'), '-4/5/-9 A=10 1141=-40 1143=50 V=-90 5111=110', 'nine short, five of them still owed');
  perform tests.tr_stock(r, 'w', 'x', 6, 20);
  return next is(tests.dld_st(r, 'x'), '2/5/-3 A=10 1141=20 1143=50 V=-30 5111=170', 'six at 20 cover the four of the first sale, then two of the second');
  v := tests.dld_ret(r, s1, '[[1,6,50]]');
  return next is(tests.sret_cost(c, (v ->> 'id')::uuid), 100::numeric, 'the first sale back: two at 10 and four at the 20 that covered them');
  v := tests.dld_ret(r, l1, '[[1,5,50]]', true);
  return next is(tests.dld_st(r, 'x'), '8/0/8 A=17.5 1141=140 1143=0 V=140 5111=0', 'and the second: no cost is left, eight units worth 20 + 120');
  return query select * from tests.dld_ties(r, 'the end');
end $t$;

create or replace function tests.test_dld_11_reads()
returns setof text language plpgsql as $t$
declare r jsonb := tests.dld_new('dld11@x.test', false); c uuid := tests.tr_k(r, 'company'); inv uuid; imm uuid; v jsonb; n jsonb; e jsonb; today date := tests.dd_today();
begin
  perform tests.tr_stock(r, 'w', 'x', 50, 100);
  perform tests.dd_cover(c, today - 3);
  inv := (tests.dld_sell(r, '[["x",20,150],["bi",2,480,{}]]', jsonb_build_object('invoice_date', today - 3)) ->> 'id')::uuid;
  imm := (tests.dld_sell(r, '[["x",3,150]]', '{"delivery_mode":"immediate"}') ->> 'id')::uuid;
  e := tests.inv_err(format('select tests.dld_sell(%L::jsonb, ''[["x",28,150]]'')', r));
  return next is((e ->> 'code') || (e #>> '{detail,available}'), 'INSUFFICIENT_STOCK27', 'strict: 50 - 20 - 3 are available');
  n := tests.dld_note(r, 'km_u', tests.dld_pl(r, inv, '[[1,12]]'));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v := public.report_undelivered_sales(c, jsonb_build_object('limit', 1));
  return next is((v #>> '{rows,0,code}') || ' ' || (v #>> '{rows,0,days}') || ' ' || (v ->> 'truncated') || ' ' || (v #>> '{totals,lines}') || '/' || (v #>> '{totals,invoices}'),
    (v #>> '{rows,0,code}') || ' 3 true 2/1', 'the oldest first, waiting three days, two lines of one invoice');
  v := jsonb_build_array(v #> '{rows,0}', public.report_undelivered_sales(c, jsonb_build_object('limit', 1, 'after', v -> 'next')) #> '{rows,0}');
  return next is((select string_agg((z ->> 'code') || ':' || (z ->> 'sold') || '-' || (z ->> 'delivered') || '=' || (z ->> 'remaining'), ' ' order by z ->> 'code') from jsonb_array_elements(v) z), 'B1:2-0=2 X1:20-12=8', 'page by page, both lines');
  return next is(public.report_undelivered_sales(c, '{"min_days":4}') #>> '{totals,lines}', '0', 'none waits four days');
  return next is(public.report_undelivered_sales(c, jsonb_build_object('item_id', r ->> 'x', 'customer_id', r ->> 'cc')) #>> '{totals,lines}', '1', 'by item and customer');
  return next is(tests.inv_err(format('select public.report_undelivered_sales(%L, ''{"x":1}'')', c)) #>> '{detail,errors,0,code}', 'unknown_key', 'an unknown filter');
  -- the slips
  v := public.report_stock_slips(c, jsonb_build_object('source_id', inv, 'source_type', 'sales_invoice', 'lines', true));
  return next is(jsonb_array_length(v -> 'rows') || ' ' || (v #>> '{rows,0,source}') || ' ' || (v #>> '{rows,0,direction}') || ' ' || (v #>> '{rows,0,number}') || ' ' || (v #>> '{rows,0,lines,0,qty}') || ' ' || (v #>> '{rows,0,lines,0,remaining}'),
    '1 delivery_note out ' || (n ->> 'number') || ' 12 8', 'the slips of a later invoice are its notes, with what is left');
  return next is(v #>> '{rows,0,note,invoice_id}', inv::text, 'and lead to it');
  v := public.report_stock_slips(c, jsonb_build_object('source_id', imm));
  return next ok(v #>> '{rows,0,source}' = 'sales_invoice' and v #>> '{rows,0,note,number}' like 'DN-%', 'an immediate invoice''s slip has the number of its note');
  return next is(public.report_stock_slips(c, jsonb_build_object('number', v #>> '{rows,0,note,number}')) #>> '{rows,0,source_id}', imm::text, 'found by it');
  return next is(public.report_stock_slips(c, jsonb_build_object('number', n ->> 'number')) #>> '{rows,0,source_id}', n ->> 'id', 'as a later one by its own');
  return next is(jsonb_array_length(public.report_stock_slips(c, '{"source":"delivery_note"}') -> 'rows'), 1, 'the filter of the source');
  perform tests.dld_rev(r, 'km_u', (n ->> 'id')::uuid);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v := public.report_stock_slips(c, '{"source":"delivery_note"}');
  return next is((select string_agg((z ->> 'direction') || (z ->> 'reversal') || (z ->> 'cancelled'), ' ' order by z ->> 'direction') from jsonb_array_elements(v -> 'rows') z), 'intruefalse outfalsetrue', 'reversed: the slip is void and its reversal stands');
  -- the profit of the item: the later invoice's cost is on its own day
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.report_item_profitability(c, jsonb_build_object('from', today - 3, 'to', today));
  return next is((select (z ->> 'sales')::numeric || '/' || (z ->> 'cost')::numeric from jsonb_array_elements(v -> 'rows') z where z ->> 'code' = 'X1'), '3450.00/2300.00', 'sales 23 x 150, cost 23 x 100, delivered or not');
  perform tests.as_postgres();
end $t$;
