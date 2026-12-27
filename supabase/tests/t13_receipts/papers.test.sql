-- T013 PR 1 (migrations 20270130000001 and 02): a warehouse for each line of a purchase, and the numbered paper of its goods.
--   rcp_01 one purchase into two warehouses: moves, average, entry, two papers; the answers; cancelled: each warehouse gives back its own
--   rcp_02 the draft: the warehouse of a line and its refusals; a page older than the system (ref 44)
--   rcp_03 dates and stopped warehouses, judged per warehouse
--   rcp_04 a cancel judges «consumed» where the goods went in; an invoice posted before the papers existed cancels without one
--   rcp_05 who reads a paper, no price on it, nothing of it changes; the permission
--   rcp_06 a warehouse named by a draft purchase is not stopped
--   rcp_07 the stock slips carry the paper's number and are found by it
-- Helpers: tests.rcp_* (helpers.test.sql), pin_* (purchases_invoices), po_new / po_count (purchases_orders), sinv_* (sales), tr_* / stk_* / dd_* (inventory).

create or replace function tests.test_rcp_01_two_warehouses()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp01@x.test'); c uuid := tests.tr_k(r, 'company'); w uuid := tests.tr_k(r, 'w'); w2 uuid := tests.tr_k(r, 'w2'); d jsonb; p jsonb; v uuid; n record; o jsonb;
begin
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'x'), 20)), '{"status": "sent"}');
  d := tests.rcp_two(r);
  d := jsonb_set(d, '{lines,1,order_line_id}', o -> 'lines' -> 0 -> 'line_id');
  d := tests.pin_save(r, 'user', d); v := (d ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is((select array_agg(l.warehouse_id order by l.line_no) from public.purchase_invoice_lines l where l.invoice_id = v), array[w, w2, w2], 'every line is stored with its warehouse');
  return next is((select jsonb_agg(l -> 'warehouse_id' order by l -> 'line_no') from jsonb_array_elements(d -> 'lines') l), jsonb_build_array(null, w2, w2), 'the answer names a line''s warehouse where it is not the invoice''s');
  return next is(d -> 'lines' -> 0 ? 'warehouse_id', false, '... and has no such key elsewhere');
  p := tests.pin_post(r, 'user', v);
  perform tests.as_postgres();
  return next is((select jsonb_agg(l -> 'warehouse_id' order by l -> 'line_no') from jsonb_array_elements(p -> 'lines') l), jsonb_build_array(null, w2, w2), 'the post answers the same');
  return next is((tests.rcp_stock(r, 'w'), tests.rcp_stock(r, 'w2')), ('X1:10'::text, 'X1:5 Y1:3'::text), 'the goods are where their lines say');
  return next is((select array_agg((i.code, trim_scale(k.avg_cost_base), k.stock_value_base)::text order by i.code) from public.item_costs k join public.items i on i.id = k.item_id where k.company_id = c and i.code in ('X1', 'Y1')),
                 array['(X1,121,1815.00)', '(Y1,55,165.00)'], 'one average for the company: (1,000 + 100 + 650 + 65) / 15 = 121; (150 + 15) / 3 = 55');
  return next is(tests.pin_entry(c, 'purchase_invoice', v), '1141:1980.00:0.00,2111:0.00:1980.00', 'one entry, as for one warehouse');
  return next is((select trim_scale(received_qty) from public.purchase_order_lines where id = (o -> 'lines' -> 0 ->> 'line_id')::uuid), 5::numeric, 'the order received what its line brought, whatever the warehouse');
  -- the papers
  return next is((select array_agg(number order by number) from public.receipt_notes where invoice_id = v), array['GRN-MAIN-000001', 'GRN-MAIN-000002'], 'a numbered paper for each warehouse');
  return next is((select count(distinct (branch_id, kind, status, supplier_id, note_date, created_by, client_request_id, journal_entry_id))::int from public.receipt_notes where invoice_id = v), 1, 'both alike:');
  select * into n from public.receipt_notes where invoice_id = v and warehouse_id = w2;
  return next is((n.branch_id, n.kind, n.status, n.supplier_id, n.note_date, n.created_by), (tests.tr_k(r, 'main'), 'immediate'::text, 'posted'::text, tests.tr_k(r, 's1'), tests.dd_today(), tests.tr_k(r, 'user')), '... of the invoice''s branch, supplier and day');
  return next is((n.client_request_id, n.request_hash, n.journal_entry_id)::text, '(,,)', '... with no request and no entry of its own');
  return next is((select array_agg((l.line_no, i.code, trim_scale(l.qty), trim_scale(l.base_qty), b.batch_no, trim_scale(l.remaining_base), l.stock_move_id, l.unit_id = tests.tr_k(r, 'piece'))::text order by l.line_no)
                    from public.receipt_note_lines l join public.items i on i.id = l.item_id left join public.batches b on b.id = l.batch_id where l.note_id = n.id),
                 array['(1,X1,5,5,,0,,t)', '(2,Y1,3,3,B1,0,,t)'], 'its lines: item, unit, quantity, batch, nothing left; the goods'' moves are the invoice''s');
  return query select * from tests.pin_ties(c, 'posted: ');
  -- cancelled
  perform tests.pin_cancel(r, 'user', v, 'سُجّلت مرتين');
  perform tests.as_postgres();
  return next is((tests.rcp_stock(r, 'w'), tests.rcp_stock(r, 'w2')), (''::text, ''::text), 'cancelled: each warehouse gave back its own');
  return next is((select array_agg((case m.warehouse_id when w then 'W' else 'W2' end, trim_scale(m.qty))::text order by m.warehouse_id = w desc, m.qty) from public.stock_moves m where m.source_id = v and m.move_type = 'purchase_return'),
                 array['(W,-10)', '(W2,-5)', '(W2,-3)'], '... a move back for each move in');
  return next is((select sum(stock_value_base) from public.item_costs k join public.items i on i.id = k.item_id where k.company_id = c and i.code in ('X1', 'Y1')), 0.00, '... and nothing of its value is left');
  return next is((select array_agg((number, status, reverse_reason, reversed_by = tests.tr_k(r, 'user'), reverse_date = tests.dd_today(), reverse_request_id, reversal_entry_id)::text order by number) from public.receipt_notes where invoice_id = v),
                 array['(GRN-MAIN-000001,reversed,"سُجّلت مرتين",t,t,,)', '(GRN-MAIN-000002,reversed,"سُجّلت مرتين",t,t,,)'], 'the papers keep their numbers and are reversed with the invoice''s reason');
  return next is((select trim_scale(received_qty) from public.purchase_order_lines where id = (o -> 'lines' -> 0 ->> 'line_id')::uuid), 0::numeric, 'the order awaits the goods again');
  return query select * from tests.pin_ties(c, 'cancelled: ');
  -- the next numbers go on; a purchase into one warehouse has one paper, a carton is counted in cartons
  p := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'bi'), 2, 240, jsonb_build_object('unit_id', r ->> 'carton')), tests.pin_l(tests.tr_k(r, 'x'), 1, 7))));
  perform tests.as_postgres();
  return next is((select array_agg((g.number, l.line_no, trim_scale(l.qty), trim_scale(l.factor), trim_scale(l.base_qty))::text order by l.line_no) from public.receipt_notes g join public.receipt_note_lines l on l.note_id = g.id where g.invoice_id = (p ->> 'id')::uuid),
                 array['(GRN-MAIN-000003,1,2,12,24)', '(GRN-MAIN-000003,2,1,1,1)'], 'one warehouse, one paper; its quantity in the unit of the line');
  -- a branch has its own numbers
  p := tests.pin_posted(r, jsonb_build_object('warehouse_id', r ->> 'wb', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, 7))));
  perform tests.as_postgres();
  return next is((select number from public.receipt_notes where invoice_id = (p ->> 'id')::uuid), 'GRN-B-000001', 'the numbers are the branch''s');
end $$;

create or replace function tests.test_rcp_02_draft()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp02@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); w2 uuid := tests.tr_k(r, 'w2'); v uuid; d jsonb; old jsonb; was timestamptz; fp text; mv int; tr uuid; k record; req uuid := gen_random_uuid();
begin
  perform tests.as_postgres();
  select id into tr from public.warehouses where company_id = c and kind = 'transit' limit 1;
  for k in select * from (values ('of another branch', r -> 'wb', 'branch_mismatch'), ('in transit', to_jsonb(tr), 'transit'), ('unknown', to_jsonb(gen_random_uuid()), 'not_found')) q(name, id, code) loop
    return next is(tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5), tests.pin_l(x, 1, 5, jsonb_build_object('warehouse_id', k.id))))),
                   jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('line', 2, 'field', 'warehouse_id', 'code', k.code, 'warehouse_id', k.id)))), 'a warehouse ' || k.name);
  end loop;
  return next is(tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5, '{"warehouse_id": "W2"}')))) #> '{detail,errors}', '[{"line": 1, "field": "warehouse_id", "code": "invalid"}]'::jsonb, 'not an id');
  return next is(tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5, '{"weight_kg": 3}')))) #> '{detail,errors}', '[{"line": 1, "field": "weight_kg", "code": "unknown"}]'::jsonb, 'a key of a later part is still unknown');
  perform tests.as_postgres(); update public.warehouses set is_active = false where id = w2;
  return next is(tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5, jsonb_build_object('warehouse_id', w2))))) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w2)), 'a stopped one');
  return next is(tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 1, 5, jsonb_build_object('warehouse_id', w2))), jsonb_build_object('warehouse_id', w2))) #> '{detail,errors}', '[{"field": "warehouse_id", "code": "inactive"}]'::jsonb, 'the invoice''s own warehouse is said once, not for every line');
  perform tests.as_postgres(); update public.warehouses set is_active = true where id = w2;
  return next is((select count(*)::int from public.purchase_invoices where company_id = c), 0, 'nothing was written');
  -- a page older than the system: it knows no warehouse of a line, so its save would send every line to the invoice's
  d := tests.pin_save(r, 'user', tests.rcp_two(r, jsonb_build_object('request_id', req))); v := (d ->> 'id')::uuid;
  old := jsonb_build_object('id', v) || tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(x, 6, 130)));
  perform tests.as_postgres(); select updated_at into was from public.purchase_invoices where id = v; fp := tests.po_fp(c)::text; select count(*) into mv from public.stock_moves where company_id = c;
  return next is(tests.pin_serr(r, 'user', old), '{"code": "VALIDATION_FAILED", "detail": {"errors": [{"field": "lines", "code": "stale"}]}}'::jsonb, 'ref 44: refused, in the code the pages in use have a sentence for');
  return next is(tests.pin_serr(r, 'user', old || jsonb_build_object('warehouse_id', w2)) #> '{detail,errors}', '[{"field": "lines", "code": "stale"}]'::jsonb, '... also when it moves the invoice to the other warehouse');
  perform tests.as_postgres();
  return next is((select (i.updated_at, count(l.*), sum(l.qty))::text from public.purchase_invoices i join public.purchase_invoice_lines l on l.invoice_id = i.id where i.id = v group by i.updated_at), (was, 3, 18.000000)::text, 'nothing was written');
  return next is((tests.po_fp(c)::text, (select count(*)::int from public.stock_moves where company_id = c), (select count(*)::int from public.journal_entries where company_id = c and source_id = v), (select count(*)::int from public.receipt_notes where company_id = c)),
                 (fp, mv, 0, 0), '... no stock, no entry, no paper');
  return next is(tests.pin_save(r, 'user', tests.rcp_two(r, jsonb_build_object('request_id', req))) ->> 'replayed', 'true', 'the request that made it is answered again');
  return next is(tests.pin_serr(r, 'user', jsonb_set(old, '{lines,0,warehouse_id}', 'null')), null, 'a page that knows the key says what it wants');
  perform tests.as_postgres();
  return next is((select array_agg(distinct warehouse_id) from public.purchase_invoice_lines where invoice_id = v), array[tests.tr_k(r, 'w')], '... here: every line to the invoice''s warehouse');
  return next is(tests.pin_serr(r, 'user', old), null, 'now the old page loses nothing, and saves');
  perform tests.as_postgres(); update public.purchase_invoice_lines set warehouse_id = null where invoice_id = v;
  return next is(tests.pin_serr(r, 'user', old || jsonb_build_object('warehouse_id', w2)), null, 'a draft from before the column: the old page saves it, and may move it whole');
  perform tests.as_postgres();
  return next is((select array_agg(distinct warehouse_id) from public.purchase_invoice_lines where invoice_id = v), array[w2], '... all its lines');
end $$;

create or replace function tests.test_rcp_03_dates_and_stopped()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp03@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); y date := tests.dd_today() - 1; k uuid; v uuid; kn text; e jsonb;
begin
  perform tests.dd_cover(c, y); perform tests.as_postgres();
  perform tests.tr_stock(r, 'w2', 'x', 4, 100);
  k := tests.dd_count(r, 'w2', '{}'::jsonb, jsonb_build_array(tests.cn_l(x, 4)), tests.dd_today());
  select number into kn from public.stock_counts where id = k;
  v := tests.pin_draft(r, 'user', tests.rcp_two(r, jsonb_build_object('invoice_date', y)));
  e := tests.pin_perr(r, 'user', v);
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(
     jsonb_build_object('line', 2, 'field', 'invoice_date', 'code', 'before_count', 'count_id', k, 'count_number', kn, 'count_date', tests.dd_today())))), 'the count of the second warehouse stops its own line and no other');
  -- without that line: the first warehouse was not counted
  v := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 10, 100, '{"warehouse_id": null}')), jsonb_build_object('invoice_date', y)));
  return next is(tests.pin_perr(r, 'user', v), null, 'the same item of the same day into the first warehouse is posted');
  -- a day without a fiscal year is said once, not for each warehouse
  perform tests.as_postgres();
  v := tests.pin_draft(r, 'user', tests.rcp_two(r));
  perform tests.as_postgres(); update public.purchase_invoices set invoice_date = date '1999-05-05' where id = v;
  return next is((select count(*)::int from jsonb_array_elements(tests.pin_perr(r, 'user', v) #> '{detail,errors}') q where q ->> 'code' = 'no_fiscal_period'), 1, 'a refusal that is the document''s is said once');
  -- a line's warehouse stopped behind the draft
  perform tests.as_postgres(); update public.purchase_invoices set invoice_date = null where id = v; update public.warehouses set is_active = false where id = tests.tr_k(r, 'w2');
  return next is(tests.pin_perr(r, 'user', v) #> '{detail,errors}', jsonb_build_array(jsonb_build_object('line', 2, 'field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', r ->> 'w2'), jsonb_build_object('line', 3, 'field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', r ->> 'w2')), 'the post judges the lines'' warehouses again');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.receipt_notes where invoice_id = v), 0, 'a refused post leaves no paper');
end $$;

create or replace function tests.test_rcp_04_consumed()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp04@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; e jsonb; s jsonb;
begin
  v := (tests.pin_posted(r, tests.rcp_two(r)) ->> 'id')::uuid;
  -- plenty of x in the first warehouse; one left the second
  perform tests.tr_stock(r, 'w', 'x', 100, 121); perform tests.tr_stock(r, 'w2', 'x', -1, null);
  e := jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('reason', 'consumed', 'line', 2, 'item_id', x, 'received', 5, 'available', 4));
  return next is(tests.pin_cerr(r, 'user', v), e, 'the second warehouse holds less than it received: refused, whatever the first one holds');
  perform tests.tr_stock(r, 'w2', 'x', 1, 121);
  -- sold from the second warehouse and not delivered
  s := tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(x, 2, 200)), jsonb_build_array(tests.sinv_p('credit', 400)),
         jsonb_build_object('customer_id', r ->> 'cc', 'delivery_mode', 'later', 'warehouse_id', r ->> 'w2'))));
  return next is(tests.pin_cerr(r, 'user', v), jsonb_set(e, '{detail,available}', '3'), 'the goods a customer bought from there are not there to go back');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.sales_invoice_cancel(c, (s ->> 'id')::uuid, 'سبب');
  perform tests.as_postgres();
  return next is((select array_agg(distinct status) from public.receipt_notes where invoice_id = v), array['posted'], 'a refused cancel leaves the papers in force');
  return next is(tests.pin_cerr(r, 'user', v), null, 'both back: cancelled');
  perform tests.as_postgres();
  return next is((tests.rcp_stock(r, 'w'), tests.rcp_stock(r, 'w2')), ('X1:100'::text, ''::text), 'each from its own');
  return query select * from tests.pin_ties(c, 'cancelled: ');
  -- an invoice of before: no line has a warehouse and no paper was issued
  v := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 6, 10)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  alter table public.receipt_note_lines disable trigger receipt_note_lines_guard; alter table public.receipt_notes disable trigger receipt_notes_guard;
  delete from public.receipt_note_lines l using public.receipt_notes n where n.id = l.note_id and n.invoice_id = v; delete from public.receipt_notes where invoice_id = v;
  alter table public.receipt_note_lines enable trigger receipt_note_lines_guard; alter table public.receipt_notes enable trigger receipt_notes_guard;
  update public.purchase_invoice_lines set warehouse_id = null where invoice_id = v;
  return next is(tests.pin_cerr(r, 'user', v), null, 'an invoice posted before the papers existed is cancelled');
  perform tests.as_postgres();
  return next is(((select count(*)::int from public.receipt_notes where invoice_id = v), tests.rcp_stock(r, 'w')), (0, 'X1:100'::text), '... without one, from its own warehouse');
  -- a draft cancelled has no paper
  v := tests.pin_draft(r, 'user', tests.rcp_two(r));
  return next is(tests.pin_cerr(r, 'user', v, null), null, 'a draft is cancelled as before');
end $$;

create or replace function tests.test_rcp_05_readers()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp05@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb := tests.acc_new_company('rcp05o@x.test'); v uuid; n uuid; ac uuid; e text; k record;
begin
  v := (tests.pin_posted(r, tests.rcp_two(r)) ->> 'id')::uuid;
  perform tests.as_postgres();
  select id into n from public.receipt_notes where invoice_id = v and warehouse_id = tests.tr_k(r, 'w2');
  ac := tests.create_user('rcp05a@x.test'); perform tests.add_member(c, ac, 'accountant', null); r := r || jsonb_build_object('ac', ac, 'other', o ->> 'user');
  return next is((select array_agg((role_code, granted)::text order by role_code) from (select role_code, true as granted from public.role_permissions where permission = 'inventory.receipt.post') q), array['(branch_manager,t)', '(owner,t)', '(storekeeper,t)'], 'who receives goods by default');
  for k in select * from (values ('user', 2, 3), ('km_u', 2, 3), ('mgr_u', 2, 3), ('ac', 2, 3), ('kb_u', 0, 0), ('bm_u', 0, 0), ('cash_u', 0, 0), ('other', 0, 0)) q(who, notes, lines) loop
    return next is((tests.po_count(r, k.who, 'receipt_notes'), tests.po_count(r, k.who, 'receipt_note_lines')), (k.notes, k.lines), k.who || ' reads ' || k.notes || ' papers and ' || k.lines || ' lines');
  end loop;
  return next is(tests.po_count(r, 'km_u', 'purchase_invoices') + tests.po_count(r, 'km_u', 'purchase_invoice_lines'), 0, 'the storekeeper reads the paper and nothing of the purchase');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'storekeeper', 'inventory.receipt.post', false); perform public.role_override_set(c, 'cashier', 'inventory.receipt.post', true); perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  return next is((tests.po_count(r, 'km_u', 'receipt_notes'), tests.po_count(r, 'cash_u', 'receipt_notes'), tests.po_count(r, 'ac', 'receipt_notes')), (0, 2, 0), 'the owner may take it from a role or give it; an accountant without the cost view reads none');
  return next is(tests.po_err(r, 'user', format($q$select public.role_override_set(%L, 'owner', 'inventory.receipt.post', false)$q$, c)) #> '{detail,errors}', '[{"field": "role", "code": "invalid"}]'::jsonb, 'but not from the owner');
  -- no price has a place on it
  perform tests.as_postgres();
  return next is((select string_agg(table_name || '.' || column_name, ', ') from information_schema.columns where table_schema = 'public' and table_name in ('receipt_notes', 'receipt_note_lines') and column_name ~ 'cost|price|amount|total|value|currency|rate$|supplier_ref|invoice_no'), null, 'no column of a price, nor of the supplier''s own number');
  -- nothing of it changes, nobody writes it
  foreach e in array array['update public.receipt_notes set number = ''X'' where id = ', 'update public.receipt_notes set status = ''posted'' where id = ', 'delete from public.receipt_notes where id = '] loop
    return next is(tests.inv_err(e || quote_literal(n)) #>> '{detail,reason}', 'posted_is_immutable', e);
  end loop;
  return next is(tests.inv_err(format('update public.receipt_note_lines set qty = 9 where note_id = %L', n)) #>> '{detail,reason}', 'posted_is_immutable', 'nor a line');
  return next is(tests.inv_err(format($q$update public.receipt_notes set status = 'reversed', reversed_at = now(), reversed_by = created_by, reverse_date = note_date, reverse_reason = 'x', warehouse_id = %L where id = %L$q$, r ->> 'w', n)) #>> '{detail,reason}', 'posted_is_immutable', 'a reversal touches nothing else');
  return next ok(tests.rcp_msg(format($q$update public.receipt_notes set status = 'reversed', reversed_at = now(), reversed_by = created_by, reverse_date = note_date where id = %L$q$, n)) like '%receipt_notes_status_rule%', 'a reversal has its reason');
  return next ok(tests.rcp_msg(format($q$insert into public.receipt_notes (company_id, branch_id, number, kind, invoice_id, warehouse_id, supplier_id, note_date) select company_id, branch_id, 'L1', 'later', invoice_id, warehouse_id, supplier_id, note_date from public.receipt_notes where id = %L$q$, n)) like '%receipt_notes_kind_rule%', 'a later note is somebody''s request');
  return next ok(tests.rcp_msg(format($q$insert into public.receipt_notes (company_id, branch_id, number, kind, invoice_id, warehouse_id, supplier_id, note_date) select company_id, branch_id, 'L2', 'immediate', invoice_id, warehouse_id, supplier_id, note_date from public.receipt_notes where id = %L$q$, n)) like '%receipt_notes_immediate_uidx%', 'one paper for an invoice in a warehouse');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next ok(tests.rcp_msg(format('delete from public.receipt_notes where id = %L', n)) like 'permission denied%', 'no write grant');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_rcp_06_warehouse_stop()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp06@x.test'); c uuid := tests.tr_k(r, 'company'); w3 uuid; v uuid; u uuid; q text;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  w3 := (public.warehouse_upsert(c, jsonb_build_object('branch_id', r ->> 'main', 'code', 'W3', 'name_ar', 'مخزن 3')) ->> 'id')::uuid;
  v := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, 5, jsonb_build_object('warehouse_id', w3)))));
  q := format('select public.warehouse_upsert(%L, %L)', c, jsonb_build_object('id', w3, 'is_active', false));
  return next is(tests.po_err(r, 'user', q), jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'purchase_draft', 'documents', jsonb_build_array('DRAFT-' || left(v::text, 8)))), 'named by a line of a saved purchase');
  u := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 1, 5)), jsonb_build_object('warehouse_id', w3)));
  return next is(jsonb_array_length(tests.po_err(r, 'user', q) #> '{detail,documents}'), 2, '... or by the invoice itself');
  perform tests.pin_cancel(r, 'user', v, null); perform tests.pin_cancel(r, 'user', u, null);
  return next is(tests.po_err(r, 'user', q), null, 'the drafts cancelled: stopped');
end $$;

create or replace function tests.test_rcp_07_slips()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rcp07@x.test'); c uuid := tests.tr_k(r, 'company'); p jsonb; v uuid; s jsonb; g record; q jsonb;
begin
  p := tests.pin_posted(r, tests.rcp_two(r, '{"supplier_invoice_no": "SUP-771"}')); v := (p ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  s := public.report_stock_slips(c, jsonb_build_object('source_id', v, 'lines', true));
  return next is(jsonb_array_length(s -> 'rows'), 2, 'the storekeeper: a slip for each warehouse');
  for g in select * from public.receipt_notes where invoice_id = v loop
    select e into q from jsonb_array_elements(s -> 'rows') e where e ->> 'warehouse_id' = g.warehouse_id::text;
    return next is((q -> 'note', q ->> 'number', q ->> 'source', q ->> 'direction', q #>> '{party,name}'),
      (jsonb_build_object('id', g.id, 'number', g.number, 'kind', 'immediate', 'invoice_id', v, 'invoice_number', p ->> 'number'), p ->> 'number', 'purchase_invoice'::text, 'in'::text, 'مورد الخرطوم'::text), g.number || ': the invoice''s number, its paper''s, the supplier''s name');
  end loop;
  return next is(regexp_replace(s::text, '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '#', 'g') ~ '1815|1980|1100|SUP-771|"(value|unit_cost|total)"', false, 'no figure and not the supplier''s own number');
  return next is(jsonb_array_length(public.report_stock_slips(c, '{"number": "GRN-MAIN-000002"}') -> 'rows'), 2, 'found by the paper''s number: the slips of its purchase');
  return next is(jsonb_array_length(public.report_stock_slips(c, '{"number": "GRN-MAIN-000009"}') -> 'rows'), 0, 'a number never given finds none');
  return next is(jsonb_array_length(public.report_stock_slips(c, jsonb_build_object('number', p ->> 'number')) -> 'rows'), 2, 'the purchase''s own number as before');
  perform tests.pin_cancel(r, 'user', v);
  s := public.report_stock_slips(c, jsonb_build_object('source_id', v));
  return next is((select array_agg((e ->> 'direction', e ->> 'reversal', e ->> 'cancelled', e -> 'note' <> 'null'::jsonb)::text order by e ->> 'direction', e ->> 'warehouse_id') from jsonb_array_elements(s -> 'rows') e),
                 array['(in,false,true,t)', '(in,false,true,t)', '(out,true,false,f)', '(out,true,false,f)'], 'cancelled: the papers are not in force; the goods going back have none');
end $$;
