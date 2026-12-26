-- T014-5 (migration 20270128000002): the audit log as operations ({"view": "operations"} of audit_log_list), and purchase figures hidden in both views.
--   aop_01 one item per call of the app: what leads, the record before and after, the event's facts, the notes
--   aop_02 a reader without cost, payroll, advances and purchase rights: the hidden operations are not there at all; no purchase row in either view
--   aop_03 pages: no operation cut, lost or shown twice, also when one operation is larger than a round of reading
--   aop_04 filters: the document's type, a number, the member, the dates; what is refused; one moment of two members is two operations
--   aop_05 what never leads: lines alone, a till's sign of life, an approval alone; the documents of one upload
--   aop_07 who posts vouchers and reads the log, without the cost right, cannot work out from it what a supplier is owed; a customer's side is as before
--   aop_06 the old view is what it was: every row, as the table holds it
-- A test is one transaction, so its calls share now(): tests.aop_cut moves the rows written since the last cut to a moment of their own, as if each call had been
-- a request. Helpers: purchases_payments/payments.test.sql (tests.ppay_*).

create or replace function tests.aop_cut(p_company uuid, p_minutes int)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update audit.log set occurred_at = now() - make_interval(mins => p_minutes) where company_id = p_company and occurred_at = now();
end $$;
create or replace function tests.aop(p_user uuid, p_company uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(p_user);
  return public.audit_log_list(p_company, '{"view": "operations"}'::jsonb || p_filters);
end $$;
-- "action table number" of each item, in order
create or replace function tests.aop_names(p jsonb)
returns text[] language sql immutable as $$
  select coalesce(array_agg(concat_ws(' ', e ->> 'action', e ->> 'table_name', e ->> 'document_number') order by n), '{}') from jsonb_array_elements(p -> 'items') with ordinality x(e, n) $$;
-- the items without ids, hashes and instants: a figure looked for must not be found in four digits of one of those
create or replace function tests.aop_plain(p jsonb)
returns text language sql immutable as $$
  select regexp_replace((p -> 'items')::text, '[0-9a-f]{8}-[0-9a-f-]{27}|[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.+-]+|"(id|first_id)": [0-9]+|"[a-z_]*hash": "[0-9a-f]+"', '#', 'g') $$;
-- a row of the log written by hand; p_min minutes ago
create or replace function tests.aop_row(p_company uuid, p_user uuid, p_min numeric, p_action text, p_table text, p_number text default null, p_old jsonb default null, p_new jsonb default '{}'::jsonb, p_record uuid default null)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, document_number, old_data, new_data)
  values (p_company, p_user, now() - p_min * interval '1 minute', p_action, p_table, coalesce(p_record, gen_random_uuid()), p_number, p_old, p_new);
end $$;

-- the company of 01 and 02: ten calls, ten moments. Keys: company, user (the owner), aud (a reader stripped of rights), ...
create or replace function tests.aop_world(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.ppay_new(p_email); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); v_aud uuid; s uuid; i jsonb; v jsonb; emp uuid; n int := 20;
begin
  perform tests.aop_cut(c, 100);
  s := tests.ppay_sup(r, 'مورد السجل');                                                                                                  perform tests.aop_cut(c, 20);
  perform tests.as_user(o);
  i := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', s, 'lines', jsonb_build_array(jsonb_build_object('item_id', r ->> 'a', 'qty', 7, 'unit_cost', 6173))));
                                                                                                                                         perform tests.aop_cut(c, 19);
  perform tests.as_user(o); i := public.purchase_invoice_post(c, (i ->> 'id')::uuid, gen_random_uuid());                                 perform tests.aop_cut(c, 18);
  perform tests.as_user(o);
  v := jsonb_build_object('payment', jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 400));
  perform public.cash_checked_post(c, 'supplier_payment_post', v, jsonb_build_object('confirm_negative_cash', true, 'accounts', jsonb_build_array(jsonb_build_object('cash_account_id', r ->> 'box', 'balance_after', -400))));
                                                                                                                                         perform tests.aop_cut(c, 17);
  perform tests.as_user(o); perform public.customer_upsert(c, jsonb_build_object('id', r ->> 'cc', 'credit_limit', 250000));              perform tests.aop_cut(c, 16);
  perform tests.as_user(o); emp := (public.employee_upsert(c, jsonb_build_object('full_name', 'موظف السجل', 'branch_id', r ->> 'main', 'hired_on', '2024-01-01')) ->> 'id')::uuid;
                                                                                                                                         perform tests.aop_cut(c, 15);
  perform tests.as_user(o); perform public.employee_salary_set(c, emp, jsonb_build_object('basic', 918273, 'effective_from', '2026-01-01')); perform tests.aop_cut(c, 14);
  perform tests.as_user(o); perform public.advance_create(c, jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', emp, 'amount', 5519, 'installments', 1, 'start_month', to_char(now() + interval '1 month', 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
                                                                                                                                         perform tests.aop_cut(c, 13);
  perform tests.as_user(o); perform public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', i ->> 'id', 'amount', 4447), gen_random_uuid());
                                                                                                                                         perform tests.aop_cut(c, 12);
  perform tests.as_user(o); perform public.exchange_rate_set(c, 'USD', 2700);                                                             perform tests.aop_cut(c, 11);
  v_aud := tests.create_user('aud.' || p_email); perform tests.add_member(c, v_aud, 'external_accountant', null);
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  select c, 'external_accountant', p, false from unnest(array['inventory.cost.view', 'hr.payroll.view', 'hr.advances.manage']) p;
  perform tests.aop_cut(c, 200);
  return r || jsonb_build_object('aud', v_aud, 'sup', s, 'pinv', i ->> 'id', 'emp', emp);
end $$;

create or replace function tests.test_aop_01_one_line_per_call()
returns setof text language plpgsql as $$
declare r jsonb := tests.aop_world('aop01@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; x jsonb;
begin
  v := tests.aop(tests.tr_k(r, 'user'), c, '{"limit": 10}');
  return next is(v ->> 'view', 'operations', 'the answer names its view');
  return next is(tests.aop_names(v), array['insert exchange_rates', 'purchase_return_post purchase_returns PRT-MAIN-000001', 'advance_create employee_advances PAY-MAIN-000002', 'insert employee_salary',
    'insert employees', 'update customers', 'supplier_payment_post vouchers PAY-MAIN-000001', 'purchase_invoice_post purchase_invoices PUR-MAIN-000001',
    'purchase_invoice_save_draft purchase_invoices', 'insert suppliers'], 'ten calls: ten operations, the latest first, each by what it was');
  x := v #> '{items,5}';
  return next is(((x #>> '{old_data,credit_limit}')::numeric, (x #>> '{new_data,credit_limit}')::numeric), (100000::numeric, 250000::numeric), 'a customer edited: the limit before and after');
  x := v #> '{items,6}';
  return next is((x #>> '{data,amount}', x #>> '{new_data,status}', x -> 'old_data', x #>> '{notes,0,action}', jsonb_array_length(x -> 'notes'), x ->> 'documents_count'),
                 ('400'::text, 'posted'::text, 'null'::jsonb, 'negative_cash_confirmed'::text, 1, '0'::text), 'a payment: its facts, the voucher after the whole call, the box as a note, no other line');
  x := v #> '{items,7}';
  return next is((x #>> '{old_data,status}', x #>> '{new_data,status}', (x #>> '{new_data,total}')::numeric), ('draft'::text, 'posted'::text, 43211::numeric), 'an invoice posted: draft before, posted after, 7 x 6,173');
  return next is(x ->> 'user_id', r ->> 'user', 'who did it');
end $$;

create or replace function tests.test_aop_02_hidden()
returns setof text language plpgsql as $$
declare r jsonb := tests.aop_world('aop02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'aud'); v jsonb; w jsonb; x text; n int;
  c_pur constant text[] := array['purchase_orders', 'purchase_order_lines', 'purchase_invoices', 'purchase_invoice_lines', 'purchase_invoice_extra_costs', 'purchase_returns', 'purchase_return_lines'];
begin
  v := tests.aop(a, c, jsonb_build_object('from', now() - interval '30 minutes'));
  return next is(tests.aop_names(v), array['insert exchange_rates', 'insert employees', 'update customers', 'supplier_payment_post vouchers PAY-MAIN-000001', 'insert suppliers'],
                 'without cost, payroll and advances: the salary, the advance and the three purchase operations are not there');
  return next is(v -> 'next_cursor', 'null'::jsonb, '... and nothing says that there was more');
  -- both views, whole: no figure of a purchase, a salary or an advance
  perform tests.as_user(a);
  w := public.audit_log_list(c, '{"limit": 200}');
  foreach x in array array['6173', '43211', '4447', '918273', '5519'] loop
    return next ok(strpos(tests.aop_plain(v), x) = 0, 'operations: no ' || x);
    return next ok(strpos(tests.aop_plain(w), x) = 0, 'rows: no ' || x);
  end loop;
  return next is((select count(*)::int from jsonb_array_elements(w -> 'items') e where e ->> 'table_name' = any (c_pur)), 0, 'rows: no purchase row');
  foreach x in array c_pur loop
    return next is(jsonb_array_length(public.audit_log_list(c, jsonb_build_object('table_name', x)) -> 'items'), 0, 'rows: asked for ' || x || ' by name');
  end loop;
  return next is(jsonb_array_length(public.audit_log_list(c, jsonb_build_object('record_id', r ->> 'pinv')) -> 'items'), 0, 'rows: asked by the invoice''s id');
  return next is(tests.aop_names(tests.aop(a, c, '{"table_name": "purchase_invoices"}')), '{}'::text[], 'operations: asked by type');
  return next is(tests.aop_names(tests.aop(a, c, '{"number": "PUR-"}')), '{}'::text[], 'operations: asked by number');
  return next is((select count(*)::int from jsonb_array_elements(w -> 'items') e where e ->> 'table_name' in ('document_payments', 'voucher_allocations')
                    and coalesce(e #>> '{new_data,document_type}', '') ~ '^purchase'), 0, 'rows: nor the payments and allocations that name one');
  -- the cost right alone brings them back, in both
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and permission = 'inventory.cost.view';
  v := tests.aop(a, c, '{"table_name": "purchase_invoices"}');
  return next is(tests.aop_names(v), array['purchase_invoice_post purchase_invoices PUR-MAIN-000001', 'purchase_invoice_save_draft purchase_invoices'], 'with the cost right: both operations of the invoice');
  perform tests.as_user(a);
  return next ok(jsonb_array_length(public.audit_log_list(c, '{"table_name": "purchase_invoice_lines"}') -> 'items') > 0, '... and the rows');
  -- that a payment came with a yes to a surplus (T014-3) hints at the debt
  perform tests.as_postgres();
  perform tests.aop_row(c, tests.tr_k(r, 'user'), 5, 'post', 'vouchers', 'PAY-X', null, '{"amount": 9000, "surplus_confirmed": true}');
  return next is(tests.aop(a, c, '{"number": "PAY-X"}') #> '{items,0,data}', '{"amount": 9000, "surplus_confirmed": true}'::jsonb, 'the yes to a surplus, with the cost right');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'external_accountant', 'inventory.cost.view', false);
  return next is(tests.aop(a, c, '{"number": "PAY-X"}') #> '{items,0,data}', '{"amount": 9000}'::jsonb, '... and without it');
end $$;

create or replace function tests.test_aop_03_pages()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('aop03@x.test'); c uuid; v jsonb; v_all text[] := '{}'; v_cur jsonb := null; v_sizes int[] := '{}'; i int;
begin
  c := tests.create_company_fixture(v_o, 1);
  delete from audit.log where company_id = c;
  -- 7 operations; the third holds 1,000 rows and the fifth 4,600 (more than a round and more than the largest round)
  for i in 1..7 loop
    if i in (3, 5) then
      insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, new_data)
      select c, v_o, now() - i * interval '1 minute', 'insert', 'items', gen_random_uuid(), '{"name_ar": "x"}' from generate_series(1, case i when 3 then 1000 else 4600 end);
    else
      perform tests.aop_row(c, v_o, i, 'insert', 'stock_moves');
    end if;
    perform tests.aop_row(c, v_o, i, case when i in (3, 5) then 'import_items_apply' else 'stock_count_post' end, case when i in (3, 5) then 'import_jobs' else 'stock_counts' end, 'N-' || i);
  end loop;
  for i in 1..10 loop
    v := tests.aop(v_o, c, jsonb_build_object('limit', 2, 'cursor', v_cur));
    v_all := v_all || tests.aop_names(v); v_sizes := v_sizes || jsonb_array_length(v -> 'items'); v_cur := v -> 'next_cursor';
    exit when jsonb_typeof(v_cur) = 'null';
  end loop;
  return next is(v_sizes, array[2, 2, 2, 1], 'pages of two: 2, 2, 2, 1');
  return next is(v_all, array['stock_count_post stock_counts N-1', 'stock_count_post stock_counts N-2', 'import_items_apply import_jobs N-3', 'stock_count_post stock_counts N-4',
                              'import_items_apply import_jobs N-5', 'stock_count_post stock_counts N-6', 'stock_count_post stock_counts N-7'], 'each operation once, in order, the large ones whole');
  return next is(tests.aop_names(tests.aop(v_o, c, '{"limit": 7}')), v_all, 'one page of seven: the same');
  return next is(tests.aop(v_o, c, '{"limit": 7}') -> 'next_cursor', 'null'::jsonb, '... and it is the last');
end $$;

create or replace function tests.test_aop_04_filters()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('aop04@x.test'); v_b uuid := tests.create_user('aop04b@x.test'); c uuid; f text;
begin
  c := tests.create_company_fixture(v_o, 1);
  perform tests.add_member(c, v_b, 'accountant', null);
  delete from audit.log where company_id = c;
  -- a payment that also changed a purchase invoice's row; two members at the very same moment
  perform tests.aop_row(c, v_o, 10, 'update', 'purchase_invoices', null, '{"paid": 0}', '{"paid": 5}');
  perform tests.aop_row(c, v_o, 10, 'post', 'journal_entries', 'JV-000009');
  perform tests.aop_row(c, v_o, 10, 'supplier_payment_post', 'vouchers', 'PAY-000004');
  perform tests.aop_row(c, v_b, 10, 'purchase_invoice_post', 'purchase_invoices', 'PUR-000007');
  perform tests.aop_row(c, v_b, 1500, 'update', 'customers', null, '{"name": "a"}', '{"name": "b"}');
  return next is((select array_agg(x order by x) from unnest(tests.aop_names(tests.aop(v_o, c))) x), array['purchase_invoice_post purchase_invoices PUR-000007', 'supplier_payment_post vouchers PAY-000004', 'update customers'],
                 'one moment of two members: two operations');
  return next is(tests.aop_names(tests.aop(v_o, c, '{"table_name": "purchase_invoices"}')), array['purchase_invoice_post purchase_invoices PUR-000007'], 'by type: the invoice''s own, not the payment that touched one');
  return next is(tests.aop_names(tests.aop(v_o, c, '{"table_name": "vouchers"}')), array['supplier_payment_post vouchers PAY-000004'], 'by type: vouchers');
  return next is(tests.aop_names(tests.aop(v_o, c, '{"number": " pur-0 "}')), array['purchase_invoice_post purchase_invoices PUR-000007'], 'by a part of the number, any case, trimmed');
  return next is(tests.aop_names(tests.aop(v_o, c, '{"number": "JV-000009"}')), array['supplier_payment_post vouchers PAY-000004'], 'by the entry''s number: the operation that posted it');
  return next is(tests.aop_names(tests.aop(v_o, c, '{"number": "%"}')), '{}'::text[], 'a pattern sign is a letter like another');
  return next is(tests.aop_names(tests.aop(v_o, c, jsonb_build_object('user_id', v_b))), array['purchase_invoice_post purchase_invoices PUR-000007', 'update customers'], 'by member');
  return next is(tests.aop_names(tests.aop(v_o, c, jsonb_build_object('to', now() - interval '1 day'))), array['update customers'], 'up to a day ago');
  return next is(tests.aop_names(tests.aop(v_o, c, jsonb_build_object('from', now() - interval '1 day', 'table_name', 'customers'))), '{}'::text[], 'from a day ago, customers: none');
  foreach f in array array['{"action": "post"}', '{"record_id": "00000000-0000-4000-8000-000000000001"}', '{"view": "rows"}', '{"limit": 0}', '{"cursor": {"id": 1}}', jsonb_build_object('number', repeat('9', 61))::text] loop
    return next throws_ok(format('select tests.aop(%L, %L, %L)', v_o, c, f), 'P0001', 'VALIDATION_FAILED', 'refused: ' || left(f, 40));
  end loop;
end $$;

create or replace function tests.test_aop_05_what_never_leads()
returns setof text language plpgsql as $$
declare v_o uuid := tests.create_user('aop05@x.test'); c uuid; t uuid := gen_random_uuid(); v jsonb; i int;
begin
  c := tests.create_company_fixture(v_o, 1);
  delete from audit.log where company_id = c;
  perform tests.aop_row(c, v_o, 1, 'insert', 'stock_moves');                                                          -- lines and moves alone: a trace of something hidden
  perform tests.aop_row(c, v_o, 1, 'update', 'stock_balances', null, '{"qty": 1}', '{"qty": 2}');
  perform tests.aop_row(c, v_o, 2, 'update', 'pos_terminals', null, '{"name": "t", "last_seen_at": "1"}', '{"name": "t", "last_seen_at": "2"}');
  perform tests.aop_row(c, v_o, 3, 'approval_issued', 'approval_tokens');
  perform tests.aop_row(c, v_o, 4, 'update', 'pos_terminals', null, '{"name": "t", "last_seen_at": "1"}', '{"name": "u", "last_seen_at": "2"}', t);
  return next is(tests.aop_names(tests.aop(v_o, c)), array['update pos_terminals'], 'of four moments one is an operation: the till renamed');
  -- an upload of seven sales
  for i in 1..7 loop
    perform tests.aop_row(c, v_o, 5, 'sales_invoice_post', 'sales_invoices', 'POS-' || i);
    perform tests.aop_row(c, v_o, 5, 'post', 'journal_entries', 'JV-' || i);
  end loop;
  v := tests.aop(v_o, c, '{"table_name": "sales_invoices"}') #> '{items,0}';
  return next is((v ->> 'document_number', v ->> 'documents_count', jsonb_array_length(v -> 'documents'), v #>> '{documents,0,document_number}'), ('POS-1'::text, '6'::text, 5, 'POS-2'::text),
                 'seven sales of one upload: one operation, its first, six more of which five are named');
  -- an item and its price in one call
  perform tests.aop_row(c, v_o, 6, 'update', 'items', null, '{"updated_at": "1"}', '{"updated_at": "2"}');
  perform tests.aop_row(c, v_o, 6, 'update', 'item_prices', null, '{"price": 100}', '{"price": 120}');
  v := tests.aop(v_o, c, '{"table_name": "items"}') #> '{items,0}';
  return next is((v #>> '{also,0,old_data,price}', v #>> '{also,0,new_data,price}'), ('100'::text, '120'::text), 'an item saved with another price: the price is beside it');
end $$;

create or replace function tests.test_aop_06_rows_as_before()
returns setof text language plpgsql as $$
declare r jsonb := tests.aop_world('aop06@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; w jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := public.audit_log_list(c, '{"limit": 200}');
  perform tests.as_postgres();
  select jsonb_agg(to_jsonb(l) order by l.occurred_at desc, l.id desc) into w from (select * from audit.log where company_id = c order by occurred_at desc, id desc limit 200) l;
  return next is((jsonb_array_length(v -> 'items'), (select min(n) from generate_series(0, 199) n where v -> 'items' -> n is distinct from w -> n)), (200, null::int), 'the owner''s 200 rows are the table''s own, in order');
  return next is((select array_agg(k order by k) from jsonb_object_keys(v) k), array['items', 'next_cursor'], 'the answer has the two keys it had');
end $$;

create or replace function tests.test_aop_07_the_debt()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('aop07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'acc_u'); s uuid := tests.ppay_sup(r, 'مورد'); s2 uuid; i jsonb; o jsonb; d uuid; v jsonb; w jsonb; x text; f jsonb; p jsonb; k int; v_seen text := '';
begin
  -- an opening of 7,331, an invoice of 43,211 (7 x 6,173) less 4,447; a voucher of 9,000 that names 8,123 of the invoice; an automatic payment of 40,000 that takes the rest; an opening undone
  o := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main', 'lines', '[{"amount": 7331}]'::jsonb));
  i := tests.ppay_inv(r, s, 7, 6173);
  perform public.purchase_return_post(c, jsonb_build_object('kind', 'price_credit', 'invoice_id', i ->> 'id', 'amount', 4447), gen_random_uuid());
  s2 := tests.ppay_sup(r, 'مورد ب');
  v := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s2, 'branch_id', r ->> 'main', 'lines', '[{"amount": 6262}]'::jsonb));
  perform public.supplier_opening_undo(c, (v ->> 'id')::uuid, 'خطأ');
  perform tests.ccp_fund(r, 'box', 500000);
  perform tests.as_user(a);
  d := (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier', 'party_id', s, 'amount', 9000,
          'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 8123)))) ->> 'id')::uuid;
  perform public.voucher_post(c, d);
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 37000));
  -- a customer's side, written by hand
  perform tests.aop_row(c, tests.tr_k(r, 'user'), 3, 'insert', 'voucher_allocations', null, null, '{"document_type": "sales_invoice", "amount": 7788}');
  perform tests.aop_row(c, tests.tr_k(r, 'user'), 4, 'insert', 'vouchers', null, null, '{"party_type": "customer", "draft_allocations": [{"amount": 7799}]}');
  -- with the cost right the figures are there: the test looks for what it would find
  for k in 0 .. 1 loop
    if k = 1 then
      perform tests.as_postgres();
      insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'inventory.cost.view', false), (c, 'accountant', 'audit.view', true);
    end if;
    perform tests.as_user(a); v_seen := '';
    foreach f in array array['{"limit": 200}', '{"limit": 200, "view": "operations"}']::jsonb[] loop
      loop
        w := public.audit_log_list(c, f); v_seen := v_seen || tests.aop_plain(w);
        exit when w -> 'next_cursor' = 'null'::jsonb;
        f := f || jsonb_build_object('cursor', w -> 'next_cursor');
      end loop;
    end loop;
    -- the opening, the invoice, its unit price, the credit note, what the draft named, what the automatic payment took, the opening undone
    foreach x in array array['7331', '43211', '6173', '4447', '8123', ((p #>> '{allocations,0,amount}')::numeric)::text, '6262', 'draft_allocations": [{"amount": 8123'] loop
      continue when k = 0 and x in ('draft_allocations": [{"amount": 8123');
      return next is(strpos(v_seen, x) > 0, k = 0, case k when 0 then 'with the cost right, in the log: ' else 'without it, nowhere in either view: ' end || x);
    end loop;
    return next is((v_seen ~ '37000', v_seen ~ '9000', v_seen ~ '7788', v_seen ~ '7799'), (true, true, true, true), 'the payments themselves and the customers'' allocations are listed');
  end loop;
  return next is(jsonb_array_length(public.audit_log_list(c, jsonb_build_object('record_id', o ->> 'entry_id')) -> 'items'), 0, 'asked by the id of the opening''s entry');
  return next is(tests.aop_names(tests.aop(a, c, '{"table_name": "supplier_openings"}')), '{}'::text[], 'asked by type');
end $$;
