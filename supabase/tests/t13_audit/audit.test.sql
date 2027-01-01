-- T013 PR 1: the audit log hides a receipt with its purchase from who may not see cost, and hides nothing of sales or stock work (design 5.4).
--   rca_01 every purchase table is in the list; the tables of sales and stock costs are not
--   rca_02 a purchase and its papers: not a row, a number or a quantity reaches a reader without the cost view; a sale does

-- what was done until now happened p_minutes ago: every call of a test has the time of its transaction, and the log tells calls apart by it (as the tests of T014-5 do)
create or replace function tests.rca_cut(p_company uuid, p_minutes int)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update audit.log set occurred_at = now() - make_interval(mins => p_minutes) where company_id = p_company and occurred_at = now();
end $$;

create or replace function tests.test_rca_01_the_list_is_whole()
returns setof text language plpgsql as $$
declare
  -- tables that hang on a purchase document and are still not hidden with it, each with its reason
  c_but constant text[] := array['expense_distributions',            -- in `private`, without the log's trigger: its event is on the invoice, which is hidden
                                 'expense_distribution_sources',     -- likewise
                                 'expense_distribution_shares'];     -- likewise
  hid text[]; miss text;
begin
  perform tests.as_postgres();
  hid := array(select jsonb_array_elements_text((select substring(prosrc from 'c_hidden constant jsonb := ''([^'']+)''')::jsonb from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure) -> 'inventory.cost.view'));
  -- every table with a foreign key, its own or through another such table, to a purchase document
  with recursive t(id) as (
    select unnest(array['public.purchase_invoices', 'public.purchase_orders', 'public.purchase_returns']::regclass[])::oid
    union select k.conrelid from pg_constraint k join t on k.confrelid = t.id where k.contype = 'f')
  select string_agg(x.relname, ', ' order by x.relname) into miss from t join pg_class x on x.oid = t.id where x.relname <> all (hid || c_but);
  return next is(miss, null, 'every table that hangs on a purchase document is hidden with it: add a new one to c_hidden, its two copies and the index, or say here why not');
  return next is((select count(*)::int from audit.log where table_name = any (c_but)), 0, '... and those that are not in it have no row in the log');
  return next ok('item_value_shifts' = any (hid), '... and so is the change of an item''s value without a move');
  return next is((select array_agg(x) from unnest(hid) x where x = any (array['item_costs', 'stock_moves', 'stock_move_costs', 'stock_balances', 'stock_transfer_line_costs', 'stock_adjustment_line_costs', 'stock_voucher_line_costs',
                    'sales_line_reservation_costs', 'stock_reservation_move_costs', 'batches', 'items', 'suppliers', 'journal_entries', 'vouchers', 'delivery_notes', 'sales_invoices'])), null,
                 'the costs of stock and sales are not in it: they would hide the sale, the transfer and the count that wrote them');
  return next is((select pg_get_expr(i.indpred, i.indrelid) from pg_index i join pg_class k on k.oid = i.indexrelid where k.relname = 'log_company_hidden_idx' and i.indisvalid) ~ 'receipt_notes', true, 'the index that answers it knows the new names');
  return next is((select string_agg(h.t, ', ') from (select jsonb_array_elements_text(e.value) as t from jsonb_each((select substring(prosrc from 'c_hidden constant jsonb := ''([^'']+)''')::jsonb from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure)) e) h
                   where strpos((select pg_get_expr(i.indpred, i.indrelid) from pg_index i join pg_class k on k.oid = i.indexrelid where k.relname = 'log_company_hidden_idx'), '''' || h.t || '''') = 0), null, '... every one of them');
end $$;

create or replace function tests.test_rca_02_hidden_with_the_purchase()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('rca02@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); a uuid; v uuid; n text; own text; his text;
begin
  v := tests.pin_draft(r, 'user', jsonb_set(jsonb_set(tests.rcp_two(r), '{lines,0,qty}', '7919'), '{lines,2,batch_no}', '"LOT-55"')); perform tests.rca_cut(c, 40);
  perform tests.pin_post(r, 'user', v); perform tests.rca_cut(c, 30);
  perform tests.pin_cancel(r, 'user', v, 'سبب سري'); perform tests.rca_cut(c, 20);
  perform tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 4321)), jsonb_build_array(tests.sinv_p('cash', 4321))))); perform tests.rca_cut(c, 10);
  a := tests.aud_reader(c, 'rca02r@x.test', array['inventory.cost.view']);
  own := tests.aud_all(o, c); his := tests.aud_all(a, c);
  foreach n in array array['GRN-MAIN-000001', 'GRN-MAIN-000002', '7919', 'LOT-55', 'سبب سري', 'receipt_note', 'purchase_invoice'] loop
    return next is((strpos(own, n) > 0, strpos(his, n)), (true, 0), n || ': the owner finds it, who may not see cost does not');
  end loop;
  return next ok(strpos(his, 'sales_invoice_post') > 0 and strpos(his, '4321') > 0, 'the sale is there for both');
  return next is((select count(*)::int from tests.aud_walk(a, c, '{"view": "operations", "number": "GRN-"}')), 0, 'a paper''s number answers him as one never given');
  return next is((select array_agg(e ->> 'action' order by e ->> 'action') from tests.aud_walk(o, c, '{"view": "operations"}') e where e ->> 'table_name' = 'purchase_invoices'), array['purchase_invoice_cancel', 'purchase_invoice_post', 'purchase_invoice_save_draft'], 'the papers are part of the purchase''s operations, not operations of their own');
end $$;
