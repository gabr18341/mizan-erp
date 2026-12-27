-- T013 PR 2: the account 1144, who reads what is awaited, the reports, the counts, and whole histories.
--   lat_20 the account: the chart, the engine's own; our own transfers stay on 1142; a mapping changed between the post and the receipt
--   lat_21 the backfill: twice, on a company whose 1144 is taken, and on one with no free number (a node test keeps the block identical to the migration's)
--   lat_22 the storekeeper: rows and answers, never a figure of money; the audit log
--   lat_23 «purchases not received»: rows, order, filters, pages, the value; the valuation; the reports that know nothing of what is on the way
--   lat_24 the slips of the notes
--   lat_25 a count in progress, and the notes and reversals around it
--   lat_26 a draft saved before a line had a warehouse (before 20270130000001)
--   lat_27 thirty purchases, each at once and later: the same goods, and a value within the rounding of its lines
--   lat_28 random histories: every invariant after every document
--   lat_29 what the mutants of the functions showed untested: another branch's purchase, a line that is done, cartons in the status, an immediate one cancelled
create or replace function tests.test_lat_20_account()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.rcp_new('lat20@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); k uuid := tests.acc_id(c, 'purchases_in_transit'); g uuid := tests.acc_id(c, 'goods_in_transit'); o uuid; v uuid; n uuid; tr uuid; e jsonb;
  so constant jsonb := '[{"field":"account_id","code":"system_only"}]';
begin
  return next is((select concat_ws(':', a.code, p.code, a.type, a.normal_balance, a.is_group, a.is_control, a.is_cost_sensitive, a.name_ar) from public.accounts a join public.accounts p on p.id = a.parent_id where a.id = k), '1144:114:asset:debit:f:t:t:مشتريات في الطريق', '1144 under 114');
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('entry_date', tests.dd_today(), 'branch_id', r ->> 'main',
         'lines', jsonb_build_array(jsonb_build_object('account_id', k, 'debit', 5), jsonb_build_object('account_id', tests.acc_id(c, 'cash'), 'credit', 5)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"account_id","code":"control_account"}]', 'no manual line');
  return next ok(public.opening_balances_validate(c, jsonb_build_array(jsonb_build_object('account_code', '1144', 'debit', 50)))::text like '%control_account%', 'no opening row');
  o := (public.account_upsert(c, jsonb_build_object('code', '1149', 'name_ar', 'طريق آخر', 'type', 'asset', 'parent_id', (select id from public.accounts where company_id = c and code = '114'))) ->> 'id')::uuid;
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'purchases_in_transit', %L)$q$, c, o)) -> 'detail' -> 'errors', so, 'its key goes to no other account');
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'purchases_in_transit', %L, %L)$q$, c, o, r ->> 'main')) -> 'detail' -> 'errors', so, '... nor for one branch');
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'purchases_in_transit', %L)$q$, c, g)) -> 'detail' -> 'errors', so, '... nor to our transfers'' own');
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'goods_in_transit', %L)$q$, c, k)) -> 'detail' -> 'errors', so, 'and no other key to it');
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'purchases_in_transit', %L)$q$, c, k), 'its key on itself changes nothing');
  -- an open transfer of 2,000 and a later purchase of 13,000: each on its own account
  perform tests.as_postgres(); perform tests.tr_stock(r, 'w', 'x', 40, 100);
  tr := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(x, tests.tr_k(r, 'piece'), 20))); perform tests.dd_send(r, 'user', tr);
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 100, 130)));
  return next is((tests.stk_key_balance(c, 'goods_in_transit'), tests.lat_1144(r)), (2000::numeric, 13000.00), '1142 2,000; 1144 13,000');
  -- the transfers' key moved to another account between the post and the receipt: nothing of the purchase changes
  perform tests.set_claims(tests.tr_k(r, 'user')); perform public.account_mapping_set(c, 'goods_in_transit', o); perform tests.as_postgres();
  n := tests.lat_note(r, v, '[[1, 100]]');
  return next is((tests.pin_entry(c, 'receipt_note', n), tests.lat_1144(r), (select transit_account_id from public.purchase_invoices where id = v)), ('1141:13000.00:0.00,1144:0.00:13000.00'::text, 0.00, k), 'the receipt empties the account the invoice was posted to');
  perform tests.as_postgres();
end $t$;

create or replace function tests.lat_backfill()
returns void language plpgsql as $f$
begin
  perform tests.as_postgres();
  execute $b$
-- ==== BEGIN BACKFILL T13-1144 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'purchases_in_transit'
            where g.code = '114' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'purchases_in_transit' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1144', '1145', '1146', '1147', '1148', '1149']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T13: company % has no free code from 1144 to 1149 for the purchases in transit', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'purchases_in_transit'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'purchases_in_transit', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T13-1144 ====
$b$;
end $f$;
create or replace function tests.test_lat_21_backfill()
returns setof text language plpgsql as $t$
declare c uuid := (tests.acc_new_company('lat21@x.test', 'other') ->> 'company')::uuid; n bigint; v_own uuid; i int;
begin
  perform tests.as_postgres();
  delete from public.account_mappings where company_id = c and key = 'purchases_in_transit'; delete from public.accounts where company_id = c and system_key = 'purchases_in_transit';
  insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (c, (select id from public.accounts where company_id = c and code = '114'), '1144', 'مخزن الشمال', 'asset', 'debit') returning id into v_own;
  perform tests.lat_backfill();
  return next is((select code || normal_balance || is_control || is_cost_sensitive from public.accounts where company_id = c and system_key = 'purchases_in_transit'), '1145debittruetrue', 'ours takes the next free code');
  return next is((select code || name_ar || is_control || is_cost_sensitive || coalesce(system_key, '-') from public.accounts where id = v_own), '1144مخزن الشمالfalsefalse-', 'theirs is as it was');
  return next is(private.mapped_account(c, null, 'purchases_in_transit'), tests.acc_id(c, 'purchases_in_transit'), 'mapped');
  select count(*) into n from audit.log;
  perform tests.lat_backfill();
  return next is((select count(*) from audit.log), n, 'a second run writes nothing');
  -- the account is there and its mapping is not: only the mapping comes
  delete from public.account_mappings where company_id = c and key = 'purchases_in_transit'; perform tests.lat_backfill();
  return next is((select count(*)::int from public.accounts where company_id = c and code like '114_'), 5, 'no second account');
  delete from public.account_mappings where company_id = c and key = 'purchases_in_transit'; delete from public.accounts where company_id = c and system_key = 'purchases_in_transit';
  for i in 1145 .. 1149 loop insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (c, (select id from public.accounts where company_id = c and code = '114'), i::text, 'مخزن', 'asset', 'debit'); end loop;
  return next throws_like('select tests.lat_backfill()', format('T13: company %s has no free code%%', c), 'no free code: the file stops and names the company');
end $t$;

-- an answer without its ids, so that a figure is looked for in what a person reads
create or replace function tests.lat_plain(p jsonb) returns text language sql immutable as $$ select regexp_replace(regexp_replace(p::text, '"cost_visible": false|"totals": \{"lines": \d+, "invoices": \d+\}', '', 'g'), '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '#', 'g') $$;
create or replace function tests.test_lat_22_storekeeper()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.rcp_new('lat22@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); o jsonb := tests.acc_new_company('lat22o@x.test'); v uuid; wb uuid; n uuid; k record; a jsonb; t text; b jsonb; ac uuid; l jsonb;
  money constant text := '733|7337|1833|771|SUP-|value|cost|price|total|amount|net|rate|goods_|expense';
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 733.77)), '{"extra_costs": [{"amount": 77.1, "paid_by": "supplier"}], "supplier_invoice_no": "SUP-1"}');
  wb := (tests.pin_posted(r, jsonb_build_object('warehouse_id', r ->> 'wb', 'supplier_id', r ->> 's1', 'receipt_mode', 'later', 'lines', jsonb_build_array(tests.pin_l(x, 5, 9)))) ->> 'id')::uuid;
  perform tests.as_postgres(); ac := tests.create_user('lat22a@x.test'); perform tests.add_member(c, ac, 'accountant', null); r := r || jsonb_build_object('ac', ac, 'other', o ->> 'user');
  -- the note is the storekeeper's to post, and every answer he gets is searched for the figures
  b := tests.lat_np(r, v, '[[1, 4]]'); a := tests.lat_npost(r, 'km_u', b); n := (a ->> 'id')::uuid;
  return next is(a ? 'price_suggestions', false, 'no price suggestion for who may not see cost');
  t := tests.lat_plain(a) || tests.lat_plain(tests.lat_npost(r, 'km_u', b)) || tests.lat_plain(tests.lat_nerr(r, 'km_u', tests.lat_np(r, v, '[[1, 7]]'))) || tests.lat_plain(tests.lat_nerr(r, 'km_u', tests.lat_np(r, v, '[[1, 1]]', '{"note_date": "2020-01-01"}')));
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  a := public.receipt_load(c, v); t := t || tests.lat_plain(a);
  return next is(concat_ws(' ', a #>> '{invoice,supplier_name}', a #>> '{invoice,receipt_status}', a #>> '{warehouses,0,lines,0,remaining}', a #>> '{notes,0,number}'), 'مورد الخرطوم partial 6 GRN-MAIN-000001', 'what he needs: the supplier, what is left, the notes');
  a := public.report_unreceived_purchases(c); t := t || tests.lat_plain(a);
  return next is((a ->> 'cost_visible', jsonb_array_length(a -> 'rows'), a #>> '{rows,0,remaining}'), ('false'::text, 1, '6'::text), 'the list: his branch only');
  t := t || tests.lat_plain(public.report_stock_slips(c, jsonb_build_object('source_id', v, 'lines', true)));
  perform tests.tr_stock(r, 'w', 'x', -1, null);
  t := t || tests.lat_plain(tests.lat_rerr(r, n, 'km_u')); perform tests.as_postgres(); perform tests.tr_stock(r, 'w', 'x', 1, 5);
  t := t || tests.lat_plain(tests.lat_rev(r, n, 'km_u'));
  return next is((select string_agg(m[1], ',') from regexp_matches(t, '(' || money || ')', 'g') m), null, 'no figure, no word of money, not the supplier''s own number in any answer');
  -- the rows
  for k in select * from (values ('user', 2, 2, 1), ('km_u', 1, 0, 0), ('mgr_u', 2, 2, 1), ('kb_u', 1, 0, 0), ('bm_u', 1, 1, 0), ('ac', 2, 2, 1), ('cash_u', 0, 0, 0), ('other', 0, 0, 0)) q(who, qty, money, notes) loop
    return next is((tests.po_count(r, k.who, 'purchase_line_receipts'), tests.po_count(r, k.who, 'purchase_invoice_receipts'), tests.po_count(r, k.who, 'purchase_line_costs'), tests.po_count(r, k.who, 'receipt_note_line_costs')), (k.qty, k.qty, k.money, k.notes),
      format('%s reads %s quantities, %s costs, %s of a note', k.who, k.qty, k.money, k.notes));
  end loop;
  return next is(tests.po_count(r, 'km_u', 'purchase_invoices'), 0, 'and nothing of the purchase itself');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  return next is((tests.po_count(r, 'ac', 'purchase_line_receipts'), tests.po_count(r, 'ac', 'purchase_line_costs')), (0, 0), 'an accountant without the cost view reads neither');
  perform tests.as_user(tests.tr_k(r, 'ac'));
  return next is(tests.inv_err(format('select public.receipt_load(%L, %L)', c, v)) ->> 'code' || (tests.inv_err(format('select public.report_unreceived_purchases(%L)', c)) ->> 'code'), 'INSUFFICIENT_PERMISSIONINSUFFICIENT_PERMISSION', '... nor by the calls');
  l := public.audit_log_list(c, '{"limit": 200}');
  return next is(l::text ~ 'receipt_note|purchase_line|GRN-', false, 'the audit log shows him nothing of a receipt');
  perform tests.as_user(tests.tr_k(r, 'user')); l := public.audit_log_list(c, '{"limit": 200}');
  return next ok(l::text ~ 'receipt_note_post', '... and the owner all of it');
  perform tests.as_postgres();
  return next is((select string_agg(distinct key, ',' order by key) from audit.log g, jsonb_object_keys(g.new_data) key where g.company_id = c and g.action in ('receipt_note_post', 'receipt_note_reverse')), 'invoice_id,invoice_number,lines,reason,warehouse_id', 'its event says the invoice, the warehouse and the lines: never a cost');
  return next is(tests.lat_errs(tests.lat_rerr(r, n, 'kb_u')), 'BRANCH_OUT_OF_SCOPE', 'another branch''s note is not his');
end $$;

create or replace function tests.test_lat_23_reports()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat23@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); t date := tests.dd_today(); a uuid; b uuid; d uuid; j jsonb; p jsonb; before jsonb := '{}'; f text; q jsonb;
begin
  perform tests.dd_cover(c, t - 10); perform tests.as_postgres(); perform tests.tr_stock(r, 'w', 'x', 3, 10); perform tests.as_user(tests.tr_k(r, 'user'));
  foreach f in array array['report_stock_balances', 'report_low_stock', 'report_negative_stock', 'report_expiry', 'report_goods_in_transit', 'report_income_statement', 'report_item_profitability'] loop
    execute format('select public.%I(%L)', f, c) into q; before := before || jsonb_build_object(f, q);
  end loop;
  a := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 100), tests.pin_l(tests.tr_k(r, 'bi'), 2, 60, jsonb_build_object('unit_id', r ->> 'carton', 'warehouse_id', r ->> 'w2'))), jsonb_build_object('invoice_date', t - 6, 'expected_arrival_date', t + 3));
  b := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 4, 25)), jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2000));
  perform tests.as_user(tests.tr_k(r, 'user'));
  foreach f in array array['report_stock_balances', 'report_low_stock', 'report_negative_stock', 'report_expiry', 'report_goods_in_transit', 'report_income_statement', 'report_item_profitability'] loop
    execute format('select public.%I(%L)', f, c) into q;
    return next is(q, before -> f, f || ': what is on the way changes nothing in it');
  end loop;
  j := public.report_unreceived_purchases(c);
  return next is((select string_agg(concat_ws(' ', e ->> 'code', e ->> 'ordered', e ->> 'received', e ->> 'remaining', e ->> 'unit_ar', e ->> 'days', e ->> 'value'), ' | ' order by o) from jsonb_array_elements(j -> 'rows') with ordinality z(e, o) where e ->> 'invoice_id' = a::text) is not null, true, 'rows');
  return next is((select array_agg(e ->> 'days' order by o) from jsonb_array_elements(j -> 'rows') with ordinality z(e, o)), array['6', '6', '0'], 'the oldest invoice first');
  return next is(j -> 'totals', '{"lines": 3, "invoices": 2, "value": 201120.00}', 'the total is the balance of 1144: 1,000 + 120 + 200,000');
  return next is((select e - 'invoice_id' - 'line_id' - 'item_id' - 'warehouse_id' - 'supplier_id' - 'invoice_number' - 'name_ar' - 'name_en' - 'warehouse_name' - 'warehouse_name_en' - 'unit_en' from jsonb_array_elements(j -> 'rows') e where e ->> 'code' = 'B1'),
    jsonb_build_object('code', 'B1', 'days', 6, 'short', 0, 'value', 120.00, 'ordered', 2, 'received', 0, 'remaining', 2, 'supplier', 'مورد الخرطوم', 'unit_ar', (select name_ar from public.units where id = tests.tr_k(r, 'carton')), 'invoice_date', t - 6, 'expected_arrival_date', t + 3), 'a row, in the line''s unit');
  return next is((select array_agg(jsonb_array_length(public.report_unreceived_purchases(c, z) -> 'rows') order by o) from jsonb_array_elements(jsonb_build_array(jsonb_build_object('supplier_id', r ->> 's2'), jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'w2')),
      jsonb_build_object('item_id', x), jsonb_build_object('days_min', 6), jsonb_build_object('days_min', 7), jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b')))) with ordinality y(z, o)), array[1, 1, 2, 2, 0, 0], 'by supplier, warehouse, item, days, branch');
  p := public.report_unreceived_purchases(c, '{"limit": 2}');
  return next is(((p ->> 'truncated')::boolean, jsonb_array_length(public.report_unreceived_purchases(c, jsonb_build_object('limit', 2, 'after', p -> 'next')) -> 'rows')), (true, 1), 'page by page');
  return next is(tests.inv_err(format($q$select public.report_unreceived_purchases(%L, '{"import": "yes", "days_min": -1, "limit": 0, "supplier_id": 5}')$q$, c)) #> '{detail,errors}',
    '[{"field": "filters", "code": "unknown_key", "key": "import"}, {"field": "supplier_id", "code": "invalid"}, {"field": "days_min", "code": "invalid"}, {"field": "limit", "code": "invalid"}]', 'what it does not know is refused');
  j := public.report_stock_valuation(c);
  return next is((j #> '{totals,purchases_in_transit_value}', j #> '{totals,in_transit_value}'), ('201120.00'::jsonb, '0'::jsonb), 'the valuation: purchases on the way beside our own transfers, no part of the value');
  return next is(public.report_stock_valuation(c, jsonb_build_object('item_id', x)) #> '{totals,purchases_in_transit_value}', '201000.00', '... of one item');
  return next is(public.report_stock_valuation(c, jsonb_build_object('warehouse_ids', jsonb_build_array(r ->> 'w'))) -> 'totals' ? 'purchases_in_transit_value', false, '... and not for a part of the company');
  return next ok(tests.lat_plain(public.report_balance_sheet(c)) like '%"1144"%', 'the balance sheet shows 1144 as a line of its own');
  perform tests.as_postgres();
  return next is(tests.lat_1144(r), 201120.00, '1144');
  perform tests.lat_note(r, b, '[[1, 4]]'); perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.report_unreceived_purchases(c) -> 'totals', '{"lines": 2, "invoices": 1, "value": 1120.00}', 'received: gone from the list');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_lat_24_slips()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat24@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); y uuid := tests.tr_k(r, 'y'); v uuid; n uuid; a jsonb; s jsonb; num text;
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(bi, 3, 120, jsonb_build_object('unit_id', r ->> 'carton')), tests.pin_l(y, 10, 5))); select number into num from public.purchase_invoices where id = v;
  a := tests.lat_np(r, v, '[[1, 1], [2, 4, {"batch_no": "B1", "expiry_date": "2031-01-31"}]]'); a := jsonb_set(a, '{lines,2}', jsonb_build_object('invoice_line_id', tests.rcp_line(v, 1), 'qty', 7, 'unit_id', r ->> 'piece'));
  n := (tests.lat_npost(r, 'user', a) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  s := public.report_stock_slips(c, jsonb_build_object('source_id', n, 'source_type', 'receipt_note', 'lines', true)) -> 'rows';
  return next is(jsonb_array_length(s), 1, 'a note is one slip');
  s := s -> 0;
  return next is(concat_ws(' ', s ->> 'source', s ->> 'direction', s ->> 'number', s ->> 'reversal', s ->> 'cancelled', s #>> '{party,kind}', s #>> '{party,name}', s #>> '{note,kind}', s #>> '{note,invoice_number}', s ->> 'value'), 'receipt_note in GRN-MAIN-000001 false false supplier مورد الخرطوم later ' || num || ' 210.00', 'its number, supplier, invoice, and its value for who sees cost: 19 x 10 + 20');
  return next is((select string_agg(concat_ws(' ', e ->> 'code', e ->> 'qty', case when e ->> 'unit_ar' = (select u.name_ar from public.units u where u.id = tests.tr_k(r, 'carton')) then 'carton' else 'piece' end, e ->> 'batch_no', 'left', e ->> 'remaining'), ' | ' order by e ->> 'code', (e ->> 'qty')::numeric) from jsonb_array_elements(s -> 'lines') e),
    'B1 1 carton left | B1 7 piece left 17 | Y1 4 piece B1 left 6', 'its lines as they were counted; what is left is said once for the invoice''s line');
  return next is((jsonb_array_length(public.report_stock_slips(c, jsonb_build_object('source_id', v)) -> 'rows'), jsonb_array_length(public.report_stock_slips(c, '{"number": "GRN-MAIN-000001"}') -> 'rows'), jsonb_array_length(public.report_stock_slips(c, '{"source": "receipt_note"}') -> 'rows'),
    jsonb_array_length(public.report_stock_slips(c, '{"source": "purchase_invoice"}') -> 'rows')), (1, 1, 1, 0), 'found by the invoice, by its number, by its source; not as a purchase');
  perform tests.lat_rev(r, n); perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select string_agg(concat_ws(' ', e ->> 'direction', e ->> 'reversal', e ->> 'cancelled', e #>> '{note,number}'), ' | ' order by e ->> 'direction') from jsonb_array_elements(public.report_stock_slips(c, jsonb_build_object('source_id', v)) -> 'rows') e), 'in false true GRN-MAIN-000001 | out true false GRN-MAIN-000001', 'reversed: the slip is not in force, and the one that took the goods back says so');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_lat_25_count()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat25@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); t date := tests.dd_today(); v uuid; n uuid; m uuid; k uuid; f jsonb;
begin
  perform tests.dd_cover(c, t - 5); perform tests.as_postgres(); perform tests.tr_stock(r, 'w', 'x', 10, 5);
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 30, 5)), jsonb_build_object('invoice_date', t - 4)); n := tests.lat_note(r, v, '[[1, 4]]');
  k := tests.cn_start(r, 'user', 'w', jsonb_build_object('item_ids', jsonb_build_array(x))); perform tests.as_postgres();
  -- 14 in the book; 3 more arrive before the shelf is counted, 2 after; a note dated yesterday that was in the book of nobody
  m := tests.lat_note(r, v, '[[1, 3]]');
  perform tests.cn_rec(r, 'user', k, jsonb_build_array(tests.cn_l(x, 17))); perform tests.as_postgres();
  perform tests.lat_note(r, v, '[[1, 2]]');
  f := private.stock_count_figures(c, k) #> '{lines,0}';
  return next is(concat_ws(' ', trim_scale((f ->> 'seen_qty')::numeric), trim_scale((f ->> 'after_qty')::numeric), trim_scale((f ->> 'diff_qty')::numeric)), '3 2 0', 'what came before the counting is counted, what came after it is not: no difference');
  -- the first note reversed after the counting: its goods were on the shelf when it was counted, and the clock of the reversal is the note's
  perform tests.lat_rev(r, n);
  f := private.stock_count_figures(c, k) #> '{lines,0}';
  return next is(concat_ws(' ', trim_scale((f ->> 'corrected_qty')::numeric), f ->> 'corrected_moves'), '-4 1', 'a note from before the start, reversed: its goods were on the shelf that was counted');
  perform tests.lat_rev(r, m);
  f := private.stock_count_figures(c, k) #> '{lines,0}';
  return next is((f ->> 'corrected_moves')::int, (select count(*)::int from public.stock_moves z where z.source_type = 'receipt_note' and z.move_type = 'purchase_return'), 'both reversals are known as reversals of what the counter saw');
  return next is(trim_scale((f ->> 'corrected_qty')::numeric), -7::numeric, '... 4 and 3 that were never there');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.stock_count_submit(c, k); perform public.stock_count_post(c, k); perform tests.as_postgres();
  return next is(tests.stk_qty(c, x), 19::numeric, 'posted: 17 counted and 2 that came after');
  return next is(tests.lat_broken(r), null, 'the invariants');
  -- a later purchase cancelled while a count stands touches no count
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 5, 5)));
  return next is(tests.pin_cerr(r, 'user', v), null, 'a purchase that never arrived is cancelled');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_lat_26_old_draft()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat26@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; n uuid;
begin
  v := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 6, 10)))); perform tests.as_postgres();
  update public.purchase_invoice_lines set warehouse_id = null where invoice_id = v;       -- as it was before the column
  perform tests.pin_post(r, 'user', v); perform tests.as_postgres();
  return next is((tests.rcp_stock(r, 'w'), (select string_agg(number || ':' || (warehouse_id = tests.tr_k(r, 'w')), ',') from public.receipt_notes where invoice_id = v)), ('X1:6'::text, 'GRN-MAIN-000001:true'::text), 'posted into the invoice''s warehouse, with its paper');
  -- and one received later
  v := tests.pin_draft(r, 'user', tests.lat_pl(r, jsonb_build_array(tests.pin_l(x, 6, 10)))); perform tests.as_postgres(); update public.purchase_invoice_lines set warehouse_id = null where invoice_id = v;
  perform tests.pin_post(r, 'user', v); perform tests.as_postgres();
  return next is((select warehouse_id from public.purchase_line_receipts where invoice_id = v), tests.tr_k(r, 'w'), 'awaited in the invoice''s warehouse');
  n := tests.lat_note(r, v, '[[1, 6]]');
  return next is(tests.rcp_stock(r, 'w'), 'X1:12', '... and received there');
end $$;

-- ---------------------------------------------------------------- the oracle and the random histories
create or replace function tests.lat_pick(p_n int) returns int language sql volatile as $$ select 1 + floor(random() * p_n)::int $$;
create or replace function tests.test_lat_27_oracle()
returns setof text language plpgsql as $$
declare
  a jsonb := tests.rcp_new('lat27a@x.test'); b jsonb := tests.rcp_new('lat27b@x.test'); i int; k int; z jsonb; w text; sup text; x jsonb; ls jsonb; o jsonb; va uuid; vb uuid; rate numeric; allowed numeric; bad text := ''; d numeric; nn jsonb; worst numeric := 0; q numeric; f numeric;
  r jsonb; tax jsonb := '{}';
begin
  foreach r in array array[a, b] loop
    perform tests.as_user(tests.tr_k(r, 'user'));
    tax := tax || jsonb_build_object(r ->> 'company', jsonb_build_object('on', public.tax_upsert(tests.tr_k(r, 'company'), '{"name_ar": "فوق", "rate": 17, "is_inclusive": false}') ->> 'id', 'in', public.tax_upsert(tests.tr_k(r, 'company'), '{"name_ar": "داخل", "rate": 15, "is_inclusive": true}') ->> 'id'));
    perform tests.as_postgres();
  end loop;
  perform setseed(0.4142);
  for i in 1 .. 30 loop
    sup := (array['s1', 's2'])[tests.lat_pick(2)]; rate := case sup when 's1' then 1 else (array[1, 2500, 2500.55, 2613.37])[tests.lat_pick(4)] end;
    ls := '[]'; 
    for k in 1 .. tests.lat_pick(4) loop
      ls := ls || jsonb_build_object('i', (array['x', 'bi', 'ci'])[tests.lat_pick(3)], 'q', tests.lat_pick(20), 'p', round((random() * 90 + 0.01)::numeric, tests.lat_pick(4)), 'd', case when random() < 0.4 then round((random() * 0.3)::numeric, 4) end, 't', (array[null, null, 'on', 'in'])[tests.lat_pick(4)]);
    end loop;
    x := case when random() < 0.5 then jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', round((random() * 200 + 0.01)::numeric, 2), 'paid_by', (array['cash', 'supplier'])[tests.lat_pick(2)]))) else '{}' end || case sup when 's2' then jsonb_build_object('exchange_rate', rate) else '{}' end;
    foreach r in array array[a, b] loop
      o := (select jsonb_agg(tests.pin_l(tests.tr_k(r, e ->> 'i'), (e ->> 'q')::numeric, (e ->> 'p')::numeric, jsonb_strip_nulls(jsonb_build_object('discount', e ->> 'd', 'tax_id', tax #>> array[r ->> 'company', e ->> 't']))) order by g) from jsonb_array_elements(ls) with ordinality h(e, g));
      z := tests.pin_pl(r, sup, o, x || case when r = b then '{"receipt_mode": "later"}' else '{}' end::jsonb);
      if r = a then va := (tests.pin_posted(r, z) ->> 'id')::uuid; else vb := (tests.pin_posted(r, z) ->> 'id')::uuid; end if;
      perform tests.as_postgres();
    end loop;
    -- received in two or three parts
    for k in 1 .. 3 loop
      nn := (select jsonb_agg(jsonb_build_array(l.line_no, case when k = 3 then y.open_qty else least(y.open_qty, tests.lat_pick(9)) end) order by l.line_no) from public.purchase_line_receipts y join public.purchase_invoice_lines l on l.id = y.line_id where y.invoice_id = vb and y.open_qty > 0);
      continue when nn is null;
      perform tests.lat_note(b, vb, nn);
    end loop;
    if exists (select 1 from public.purchase_line_receipts where invoice_id = vb and open_qty > 0) or tests.lat_1144(b) <> 0 then bad := bad || i || ' '; end if;
    -- the value of each line: the engine's amount at once, against the sum of its receipts
    for k in 1 .. jsonb_array_length(ls) loop
      select c.cost_amount into q from public.stock_moves m join public.stock_move_costs c on c.move_id = m.id where m.source_line_id = tests.rcp_line(va, k) and m.move_type = 'purchase_receipt';
      select goods_total + expense_total into f from public.purchase_line_costs where line_id = tests.rcp_line(vb, k);
      allowed := ceil(100 * (0.005 + 0.0000005 * (ls #>> array[(k - 1)::text, 'q'])::numeric + rate * 0.005 * (1 + (ls #>> array[(k - 1)::text, 'd'] is not null)::int + (coalesce(ls #>> array[(k - 1)::text, 't'], '') = 'in')::int))) / 100;
      d := abs(q - f); worst := greatest(worst, d - allowed);
      if d > allowed then bad := bad || format('%s.%s: %s against %s, allowed %s; ', i, k, q, f, allowed); end if;
    end loop;
  end loop;
  return next is(bad, '', 'each line''s value within the rounding of its paper; everything received, 1144 at 0');
  return next is((select string_agg(i2.code || ':' || trim_scale(tests.stk_qty(i2.company_id, i2.id)), ' ' order by i2.code) from public.items i2 where i2.company_id = tests.tr_k(a, 'company')), (select string_agg(i2.code || ':' || trim_scale(tests.stk_qty(i2.company_id, i2.id)), ' ' order by i2.code) from public.items i2 where i2.company_id = tests.tr_k(b, 'company')), 'the same goods');
  return next is((select sum(l.credit - l.debit) from public.journal_lines l join public.accounts n on n.id = l.account_id where n.company_id = tests.tr_k(a, 'company') and n.system_key = 'ap'), (select sum(l.credit - l.debit) from public.journal_lines l join public.accounts n on n.id = l.account_id where n.company_id = tests.tr_k(b, 'company') and n.system_key = 'ap'), 'the same debt');
  return next is(tests.stk_value(tests.tr_k(a, 'company')) + tests.stk_key_balance(tests.tr_k(a, 'company'), 'rounding'), tests.stk_value(tests.tr_k(b, 'company')) + tests.stk_key_balance(tests.tr_k(b, 'company'), 'rounding'), 'and the whole difference of the value stands on the rounding account');
  return next is(tests.lat_broken(b), null, 'the invariants');
end $$;

create or replace function tests.lat_step(r jsonb)
returns text language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); k int := tests.lat_pick(22); z text := random()::text; what text; it text := (array['x', 'x', 'bi', 'y'])[tests.lat_pick(4)]; wh text := (array['w', 'w', 'w2'])[tests.lat_pick(3)]; v uuid; l record; ls jsonb := '[]'; i int; o record; x jsonb := '{}'; b text; nn jsonb;
begin
  begin
    if k <= 5 then
      what := 'later';
      for i in 1 .. tests.lat_pick(3) loop
        it := (array['x', 'x', 'bi', 'y'])[tests.lat_pick(4)];
        ls := ls || tests.pin_l(tests.tr_k(r, it), tests.lat_pick(15), round((random() * 60 + 0.01)::numeric, tests.lat_pick(4)), jsonb_build_object('warehouse_id', r ->> (array['w', 'w', 'w2'])[tests.lat_pick(3)]) || case when it = 'bi' and random() < 0.5 then jsonb_build_object('unit_id', r ->> 'carton') else '{}' end);
      end loop;
      if random() < 0.4 then
        select q.id, q.item_id, q.unit_id into o from public.purchase_order_lines q join public.purchase_orders p on p.id = q.order_id where p.company_id = c and p.status in ('sent', 'partly_received', 'draft') order by md5(z || p.number || q.line_no) limit 1;
        if found then ls := ls || tests.pin_l(o.item_id, tests.lat_pick(6), 7.33, jsonb_build_object('unit_id', o.unit_id, 'order_line_id', o.id)); end if;
      end if;
      if random() < 0.5 then x := jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', round((random() * 90 + 0.01)::numeric, 2), 'paid_by', 'supplier'))); end if;
      if random() < 0.3 and o is null then x := x || jsonb_build_object('supplier_id', r ->> 's2', 'exchange_rate', 2500.55); end if;
      perform tests.pin_posted(r, tests.lat_pl(r, ls, x));
    elsif k <= 12 then
      what := 'receive';
      select i2.id, y.warehouse_id into l from public.purchase_line_receipts y join public.purchase_invoices i2 on i2.id = y.invoice_id where y.company_id = c and y.open_qty > 0 order by md5(z || i2.number || y.warehouse_id) limit 1;
      if not found then return what || '-'; end if;
      nn := (select jsonb_agg(jsonb_build_array(p.line_no, q.n) || case when t.track_batches then jsonb_build_array(jsonb_build_object('batch_no', 'B' || (p.line_no % 2), 'expiry_date', '2031-01-31')) else jsonb_build_array(jsonb_build_object('unit_id', t.base_unit_id)) end order by p.line_no)
               from public.purchase_line_receipts y join public.purchase_invoice_lines p on p.id = y.line_id join public.items t on t.id = y.item_id cross join lateral (select case when md5(z || p.line_no) < '6' then y.open_qty else least(y.open_qty, 1 + length(md5(z)) % 5 + p.line_no) end as n) q
              where y.invoice_id = l.id and y.warehouse_id = l.warehouse_id and y.open_qty > 0);
      perform tests.lat_note(r, l.id, nn, jsonb_build_object('warehouse_id', l.warehouse_id));
    elsif k <= 14 then
      what := 'reverse'; select n.id into v from public.receipt_notes n where n.company_id = c and n.kind = 'later' and n.status = 'posted' order by md5(z || n.number) limit 1;
      if v is null then return what || '-'; end if;
      perform tests.lat_rev(r, v);
    elsif k <= 17 then what := 'sell'; perform tests.lat_sell(r, case it when 'y' then 'x' else it end, tests.lat_pick(9), wh);
    elsif k = 18 then
      what := 'order'; perform tests.po_new_order(r, 'user', wh, 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'bi'), tests.lat_pick(3), jsonb_build_object('unit_id', r ->> 'carton')), tests.po_l(tests.tr_k(r, 'x'), tests.lat_pick(9))), jsonb_build_object('status', (array['draft', 'sent'])[tests.lat_pick(2)]));
    elsif k = 19 then
      what := 'cancel'; select i2.id into v from public.purchase_invoices i2 where i2.company_id = c and i2.status = 'posted' order by md5(z || i2.number) limit 1;
      if v is null then return what || '-'; end if;
      perform tests.as_user(tests.tr_k(r, 'user')); perform public.purchase_invoice_cancel(c, v, 'سبب');
    elsif k = 20 then
      what := 'at once'; select q.id, q.item_id, q.unit_id into o from public.purchase_order_lines q join public.purchase_orders p on p.id = q.order_id where p.company_id = c and p.status in ('sent', 'partly_received') order by md5(z || p.number || q.line_no) limit 1;
      perform tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(case when o.id is null then tests.pin_l(tests.tr_k(r, 'x'), 3, 11.1) else tests.pin_l(o.item_id, 1, 12.5, jsonb_build_object('unit_id', o.unit_id, 'order_line_id', o.id)) end), jsonb_build_object('warehouse_id', r ->> wh)));
    else what := 'count'; perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, wh), tests.tr_k(r, 'x'), (array[-2, 3])[tests.lat_pick(2)], null, null, 'count_adjust');
    end if;
  exception when sqlstate 'P0001' then
    if sqlerrm not in ('INSUFFICIENT_STOCK', 'IN_USE') and (sqlerrm <> 'VALIDATION_FAILED' or what <> 'cancel') then raise; end if;
    perform tests.as_postgres(); return what || '!';
  end;
  perform tests.as_postgres();
  return what;
end $$;
create or replace function tests.test_lat_28_random()
returns setof text language plpgsql as $$
declare r jsonb; i int; h int; w text; b text; done text[]; v uuid; n int;
begin
  for h in 1 .. 4 loop
    r := tests.rcp_new('lat28' || h || '@x.test'); perform tests.stk_neg_off(tests.tr_k(r, 'company'), (h % 2 = 0)::text); perform tests.as_postgres();
    perform tests.tr_stock(r, 'w', 'x', 20, 9.37); perform tests.as_postgres(); perform setseed(0.17 * h); done := '{}'; b := null;
    for i in 1 .. 70 loop
      w := tests.lat_step(r); done := done || w; b := tests.lat_broken(r);
      if b is not null then b := format('history %s, step %s (%s): %s', h, i, w, b); exit; end if;
    end loop;
    return next is(b, null, format('history %s: the invariants after each of 70 documents (%s)', h, (select string_agg(q.k || ' ' || q.n, ', ' order by q.k) from (select d as k, count(*) as n from unnest(done) d group by d) q)));
    -- everything that is left arrives: 1144 is empty
    for v in select distinct invoice_id from public.purchase_line_receipts where company_id = tests.tr_k(r, 'company') and open_qty > 0 loop
      for n in 1 .. 2 loop
        perform tests.lat_note(r, v, q.nn, jsonb_build_object('warehouse_id', q.wh)) from (select y.warehouse_id as wh, jsonb_agg(jsonb_build_array(p.line_no, y.open_qty, case when t.track_batches then '{"batch_no": "B9", "expiry_date": "2031-01-31"}' else jsonb_build_object('unit_id', t.base_unit_id) end) order by p.line_no) as nn
           from public.purchase_line_receipts y join public.purchase_invoice_lines p on p.id = y.line_id join public.items t on t.id = y.item_id where y.invoice_id = v and y.open_qty > 0 group by 1 order by 1 limit 1) q;
      end loop;
    end loop;
    return next is((tests.lat_1144(r), tests.lat_broken(r)), (0.00, null::text), format('history %s: all received, nothing on 1144', h));
  end loop;
end $$;
create or replace function tests.test_lat_29_edges()
returns setof text language plpgsql as $$
declare r jsonb := tests.rcp_new('lat29@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); bi uuid := tests.tr_k(r, 'bi'); a jsonb; o jsonb; ol uuid; v uuid; w uuid; d uuid;
begin
  -- two cartons of twelve and three pieces: the status counts each line in its own unit, and a line that is done is not offered again
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(bi, 2, 240, jsonb_build_object('unit_id', r ->> 'carton')), tests.pin_l(x, 3, 5)));
  perform tests.lat_note(r, v, '[[1, 1], [2, 3]]');
  return next is((select (status, ordered_qty, received_qty)::text from public.purchase_invoice_receipts where invoice_id = v), '(partial,5.000000,4.000000)', '4 of 5: a carton is one');
  perform tests.as_user(tests.tr_k(r, 'km_u')); a := public.receipt_load(c, v); perform tests.as_postgres();
  return next is((jsonb_array_length(a #> '{warehouses,0,lines}'), a #>> '{warehouses,0,lines,0,remaining}', a #>> '{warehouses,0,lines,0,remaining_base}'), (1, '1'::text, '12'::text), 'only the carton is awaited');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is(tests.inv_err(format('select public.receipt_load(%L, %L)', c, v)) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of another branch does not read it');
  perform tests.as_postgres();
  perform tests.lat_note(r, v, '[[1, 1]]');
  perform tests.as_user(tests.tr_k(r, 'km_u')); a := public.receipt_load(c, v); perform tests.as_postgres();
  return next is((a -> 'warehouses', a #>> '{invoice,receipt_status}'), ('[]'::jsonb, 'done'::text), 'all of it here: nothing is offered');
  -- an order bought in part at once and in part later: the cancel of the first gives back its own part alone
  o := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(x, 10)), '{"status": "sent"}'); ol := (o #>> '{lines,0,line_id}')::uuid;
  w := (tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(x, 4, 5, jsonb_build_object('order_line_id', ol))))) ->> 'id')::uuid;
  d := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 6, 5, jsonb_build_object('order_line_id', ol)))); perform tests.lat_note(r, d, '[[1, 2]]');
  return next is((select (received_qty, in_transit_qty)::text from public.purchase_order_lines where id = ol), '(6.000000,4.000000)', '4 at once and 2 of 6 later');
  perform tests.pin_cancel(r, 'user', w); perform tests.as_postgres();
  return next is((select (received_qty, in_transit_qty)::text from public.purchase_order_lines where id = ol), '(2.000000,4.000000)', 'the four are awaited again, the two stay');
  return next is(tests.lat_broken(r), null, 'the invariants');
end $$;
