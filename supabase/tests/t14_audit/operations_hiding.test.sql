-- T014-5 (migration 20270128000002), after its security review: what audit_log_list hides is a list of what is hidden as a main document and a list of what may stay
-- of a supplier's voucher, so these tests go through the lists, not through cases.
--   aud_01 every table hidden as a main document: planted with a figure, with side rows; nothing of its operation in either view; the lists here are the function's
--   aud_02 every column of a voucher and every key of its events: only the allowed ones reach a reader without the cost right
--   aud_03 a draft that changed its party (A1), the number of documents a payment settled (A2), a dollar payment's rate difference (A4), a purchase that made a
--          batch (A3), a supplier's line in the general opening (L3)
--   aud_04 payroll and advances: t14_audit_hr/payroll_entries.test.sql
--   aud_05 a hidden number, a kind that is hidden and one that never leads answer as what does not exist (A5; the time: supabase/perf/explain_checks.sql)
--   aud_06 an import of 2,000 items, 49 changes after it: every operation once, for the owner and for a reader without the cost right (B1)
--   aud_07 a huge operation first on a page, a hidden huge one between two pages, two members in one moment
-- Helpers: helpers.test.sql (aud_*, aop_plain), operations.test.sql (aop_*), purchases_payments (ppay_*), inventory/imports_reports (ii_*).

create or replace function tests.test_aud_01_every_hidden_kind()
returns setof text language plpgsql as $$
declare
  -- what the decision names, written here again: a table taken off the function's list fails both the comparison and its figure
  k constant jsonb := '{
    "inventory.cost.view": ["item_value_shifts", "purchase_claim_lines", "purchase_claim_settlements", "purchase_claims", "purchase_cost_spreads", "purchase_expenses",
                            "purchase_invoice_extra_costs", "purchase_invoice_lines", "purchase_invoice_receipts", "purchase_invoices", "purchase_line_costs",
                            "purchase_line_receipts", "purchase_order_lines", "purchase_orders", "purchase_return_lines", "purchase_returns", "receipt_note_line_costs",
                            "receipt_note_lines", "receipt_notes", "supplier_opening_lines", "supplier_openings"],
    "hr.payroll.view": ["payroll_adjustments", "payroll_lines", "payroll_payment_lines", "payroll_payments", "payroll_runs"],
    "hr.advances.manage": ["advance_installments", "employee_advances"]}';
  r jsonb := tests.ppay_new('aud01@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); a uuid; s record; n int := 0; fig int; v_own text; v_his text; bad text[]; lost text[];
  f jsonb;
begin
  a := tests.aud_reader(c, 'aud01r@x.test', array['inventory.cost.view', 'hr.payroll.view', 'hr.advances.manage', 'purchases.payment.post', 'purchases.suppliers.manage']);
  f := (select substring(prosrc from 'c_hidden constant jsonb := ''([^'']+)''')::jsonb from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure);
  return next is((select jsonb_object_agg(x.key, (select jsonb_agg(y order by y) from jsonb_array_elements_text(x.value) y)) from jsonb_each(f) x where k ? x.key), k, 'the function hides these tables');
  delete from audit.log where company_id = c;
  -- each: an operation with a row of the table and rows that are nobody's secret beside it, all with the figure 700001, 700002, ...
  for s in select x.key as need, t from jsonb_each(k) x, jsonb_array_elements_text(x.value) t order by 1, 2 loop
    n := n + 1; fig := 700000 + n;
    perform tests.aop_row(c, o, n, 'insert', x, case when x = 'journal_entries' then 'JV-' || fig end, null, jsonb_build_object('figure', fig, 'name_ar', s.t || fig))
       from unnest(array['batches', 'stock_moves', 'items', 'journal_entries', s.t]) x;
    perform tests.aop_row(c, o, n, 'something_post', s.t, 'NUM-' || fig, null, jsonb_build_object('total', fig));
  end loop;
  v_own := tests.aud_all(o, c); v_his := tests.aud_all(a, c);
  select array_agg(700000 + g) filter (where strpos(v_own, (700000 + g)::text) = 0), array_agg(700000 + g) filter (where strpos(v_his, (700000 + g)::text) > 0)
    into lost, bad from generate_series(1, n) g;
  return next is(n, 28, 'twenty-eight tables');
  return next is(lost, null, 'the owner finds the figure of every one');
  return next is(bad, null, 'the reader finds none, in the table''s own row or beside it');
  return next is(replace(v_his, 'null', ''), '', 'not a row is left of those operations');
  -- hidden beside what he may read: the row alone
  perform tests.as_postgres(); delete from audit.log where company_id = c;
  foreach v_own in array array['pay_components', 'employee_salary', 'employee_components', 'employee_identity', 'employee_contact', 'supplier_bank', 'voucher_allocations', 'document_payments', 'document_attachments'] loop
    fig := fig + 1;
    perform tests.aop_row(c, o, fig - 700000, 'insert', v_own, null, null, jsonb_build_object('figure', fig, 'employee_id', gen_random_uuid(), 'document_type', 'purchase_invoice'));
    perform tests.aop_row(c, o, fig - 700000, 'insert', 'employees', null, null, jsonb_build_object('full_name', 'beside ' || v_own));
    v_his := tests.aud_all(a, c);
    return next is((strpos(v_his, fig::text), strpos(v_his, 'beside ' || v_own) > 0), (0, true), v_own || ': its row is hidden, what stands beside it is not');
  end loop;
end $$;

create or replace function tests.test_aud_02_every_key()
returns setof text language plpgsql as $$
declare
  ok constant text[] := array['id', 'company_id', 'branch_id', 'type', 'status', 'was', 'number', 'voucher_date', 'entry_date', 'cash_account_id', 'to_cash_account_id', 'cash_account_name', 'party_type', 'party_id',
    'supplier_id', 'party_snapshot', 'amount', 'currency', 'created_at', 'created_by', 'updated_at', 'updated_by', 'posted_at', 'posted_by', 'cancelled_at', 'cancelled_by', 'cancel_reason', 'reason'];
  r jsonb := tests.ppay_new('aud02@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); s uuid := tests.ppay_sup(r, 'مورد'); a uuid; p jsonb; d uuid; e uuid; img jsonb; x text; seen text[];
  way record;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  p := tests.ppay_pay(r, 'user', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 400)); d := (p ->> 'id')::uuid; e := (p ->> 'journal_entry_id')::uuid;
  a := tests.aud_reader(c, 'aud02r@x.test', array['inventory.cost.view']);
  -- every column of the three tables, every key the functions put in their events, and one that nobody has thought of
  img := (select jsonb_object_agg(k, 'secret of ' || k) from (select column_name::text as k from information_schema.columns where table_schema = 'public' and table_name in ('vouchers', 'journal_entries', 'journal_lines')
            union select unnest(array['allocations', 'auto', 'entry_id', 'fx_diff_base', 'unallocated', 'surplus', 'surplus_confirmed', 'discount_earned', 'total', 'was', 'reason', 'supplier_id', 'cash_account_name',
                                      'balance_before', 'balance_after', 'a_key_of_tomorrow'])) q);
  for way in select * from (values
      ('the row of a supplier''s voucher', 'insert', 'vouchers', d, img || '{"party_type": "supplier"}', null::jsonb),
      ('... that was one before the change', 'update', 'vouchers', d, img || '{"party_type": "customer"}', img || '{"party_type": "supplier"}'),
      ('... that became one', 'update', 'vouchers', d, img || '{"party_type": "supplier"}', img || '{"party_type": "customer"}'),
      ('... deleted', 'delete', 'vouchers', d, null::jsonb, img || '{"party_type": "supplier"}'),
      ('its payment event', 'supplier_payment_post', 'vouchers', d, img, null::jsonb), ('its post event', 'post', 'vouchers', d, img, null::jsonb), ('its cancel event', 'cancel', 'vouchers', d, img, null::jsonb),
      ('an event of a voucher that is not there', 'post', 'vouchers', gen_random_uuid(), img, null::jsonb),
      ('its entry''s event', 'post', 'journal_entries', e, img, null::jsonb), ('its box', 'negative_cash_confirmed', 'journal_entries', e, img, null::jsonb),
      ('a line of its entry', 'insert', 'journal_lines', gen_random_uuid(), img || jsonb_build_object('entry_id', e, 'party_type', null), null::jsonb)) w(name, act, tab, rec, new, old) loop
    perform tests.as_postgres(); delete from audit.log where company_id = c;
    perform tests.aop_row(c, o, 1, way.act, way.tab, 'N-1', way.old, way.new, way.rec);
    seen := array(select distinct k from tests.aud_walk(a, c, '{}') i cross join lateral (select jsonb_object_keys(case when jsonb_typeof(i -> 'new_data') = 'object' then i -> 'new_data' else '{}' end)
                                       union all select jsonb_object_keys(case when jsonb_typeof(i -> 'old_data') = 'object' then i -> 'old_data' else '{}' end)) y(k) order by 1);
    return next is(seen, array(select distinct unnest from unnest(ok) where img ? unnest order by 1), way.name || ': the allowed keys, all of them and no other');
    x := tests.aud_all(a, c);
    return next is(array(select k from jsonb_object_keys(img) k where k <> all (ok) and strpos(x, 'secret of ' || k || '"') > 0), '{}'::text[], '... in both views');
  end loop;
  -- a customer's voucher is as it was
  perform tests.as_postgres(); delete from audit.log where company_id = c;
  perform tests.aop_row(c, o, 1, 'update', 'vouchers', 'N-2', img || '{"party_type": "customer"}', img || '{"party_type": "customer"}', d);
  return next is((select i -> 'new_data' from tests.aud_walk(a, c, '{}') i), img || '{"party_type": "customer"}', 'a customer''s voucher: every key');
end $$;

create or replace function tests.test_aud_03_the_review()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('aud03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid; s uuid := tests.ppay_sup(r, 'مورد'); su uuid := tests.ppay_sup(r, 'دولار', 'USD'); i jsonb; d uuid; p jsonb; pu jsonb; v text; b jsonb; it uuid;
begin
  i := tests.ppay_inv(r, s, 7, 6173); perform tests.ppay_inv(r, s, 3, 5557); perform tests.ccp_fund(r, 'box', 90000000); perform tests.aop_cut(c, 60);
  a := tests.aud_reader(c, 'aud03r@x.test', array['inventory.cost.view']);
  -- A1: the draft names 8,123 of the invoice, then a customer
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier', 'party_id', s, 'amount', 9000, 'allocations',
          jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 8123)))) ->> 'id')::uuid; perform tests.aop_cut(c, 50);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_save_draft(c, jsonb_build_object('id', d, 'type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'customer', 'party_id', r ->> 'cc', 'amount', 9000)); perform tests.aop_cut(c, 49);
  return next ok(strpos(tests.aud_all(tests.tr_k(r, 'user'), c), '8123') > 0, 'A1: the owner reads what the draft named');
  return next is(strpos(tests.aud_all(a, c), '8123'), 0, 'A1: the draft became a customer''s: what it named is not in its image before');
  -- A2: two invoices settled
  p := tests.ppay_pay(r, 'user', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 50000)); perform tests.aop_cut(c, 40);
  return next is(jsonb_array_length(p -> 'allocations'), 2, 'A2: the payment settled two invoices');
  return next is((select e -> 'data' from tests.aud_walk(a, c, '{"view": "operations"}') e where e ->> 'action' = 'supplier_payment_post'),
    jsonb_build_object('amount', 50000, 'currency', 'SDG', 'supplier_id', s), 'A2: he reads the payment, and not how many');
  -- A4: a dollar invoice at one rate, paid at another
  perform tests.ppay_inv(r, su, 1, 432.11, '{"exchange_rate": 2500}'); perform tests.aop_cut(c, 30);
  pu := tests.ppay_pay(r, 'user', jsonb_build_object('supplier_id', su, 'cash_account_id', r ->> 'usdbox', 'amount', 432.11)); perform tests.aop_cut(c, 29);
  return next ok((pu ->> 'fx_diff_base')::numeric <> 0, 'A4: the rate has changed');
  v := (select string_agg(e::text, '') from tests.aud_walk(a, c, jsonb_build_object('record_id', pu ->> 'id')) e) || coalesce((select string_agg(e::text, '') from tests.aud_walk(a, c, jsonb_build_object('record_id', pu ->> 'journal_entry_id')) e), '');
  return next is(v ~ 'fx_diff|exchange_rate|amount_base|total', false, 'A4: neither the difference, the rates nor the entry''s total');
  return next is((select count(*)::int from tests.aud_walk(a, c, '{"table_name": "journal_lines"}') e where coalesce(e -> 'new_data' ->> 'entry_id', '') = pu ->> 'journal_entry_id' or e -> 'new_data' ?| array['debit', 'credit']
                    and exists (select 1 from public.journal_lines l where l.id = (e ->> 'record_id')::uuid and l.entry_id = (pu ->> 'journal_entry_id')::uuid)), 0, 'A4: ... nor an amount of its lines');
  -- A3: a purchase that makes a batch
  perform tests.as_postgres(); perform tests.aop_cut(c, 21);
  perform tests.aop_row(c, tests.tr_k(r, 'user'), 20, x, t, n, null, '{"batch_no": "B-77"}') from (values ('insert', 'batches', null), ('insert', 'stock_moves', null), ('purchase_invoice_post', 'purchase_invoices', 'PUR-9')) q(x, t, n);
  return next is((select count(*)::int from tests.aud_walk(a, c, '{"view": "operations"}') e where e ->> 'table_name' = 'batches'), 0, 'A3: no line for the batch of a hidden purchase');
  return next is((select count(*)::int from tests.aud_walk(a, c, '{"table_name": "batches"}') e where e -> 'new_data' ->> 'batch_no' = 'B-77'), 0, 'A3: ... nor its row');
  -- L3: a supplier named by a line of the general opening
  perform tests.aop_row(c, tests.tr_k(r, 'user'), 10, 'insert', 'journal_lines', null, null, jsonb_build_object('party_type', 'supplier', 'party_id', s, 'credit', 7654321));
  return next is(strpos(tests.aud_all(a, c), '7654321'), 0, 'L3: a supplier''s line of an entry is not listed');
end $$;

create or replace function tests.test_aud_05_as_if_it_did_not_exist()
returns setof text language plpgsql as $$
declare r jsonb := tests.aop_world('aud05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'aud'); o uuid := tests.tr_k(r, 'user'); x text; f jsonb; none jsonb := '{"view": "operations", "items": [], "next_cursor": null}';
begin
  -- a purchase's picture carries the purchase's number; more hidden purchases than one look takes
  perform tests.aop_row(c, o, 300 + g, 'purchase_invoice_post', 'purchase_invoices', 'PUR-MAIN-9' || g, null, '{"total": 1}') from generate_series(1, 250) g;
  perform tests.aop_row(c, o, 600, 'document_attachment_add', 'document_attachments', 'PUR-MAIN-777', null, '{"document_type": "purchase_invoice"}');
  perform tests.aop_row(c, o, 601, 'insert', 'customers', null, null, '{"name": "قديم"}');
  return next is(tests.aop(a, c, '{"number": "ZZZ-1"}'), none, 'a number that was never given');
  foreach x in array array['PUR-MAIN-000001', 'PUR-', 'PUR-MAIN-777', 'PRT-MAIN-000001', 'PAY-MAIN-000002', 'PUR-MAIN-9250'] loop
    return next ok(jsonb_array_length(tests.aop(o, c, jsonb_build_object('number', x)) -> 'items') > 0, 'the owner finds ' || x);
    return next is(tests.aop(a, c, jsonb_build_object('number', x)), none, '... the reader gets the same answer as for a number that was never given');
  end loop;
  foreach x in array array['purchase_invoices', 'purchase_invoice_lines', 'supplier_openings', 'payroll_lines', 'employee_advances', 'journal_lines', 'no_such_table'] loop
    return next is(tests.aop(a, c, jsonb_build_object('table_name', x)), none, 'the kind ' || x);
  end loop;
  return next is(tests.aop_names(tests.aop(a, c, '{"number": "PAY-MAIN-000001"}')), array['supplier_payment_post vouchers PAY-MAIN-000001'], 'a number he may read is found');
end $$;

create or replace function tests.test_aud_06_import_between_pages()
returns setof text language plpgsql as $$
declare r jsonb := tests.ii_new('aud06@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); a uuid; n int; v text[]; who uuid; lim int;
begin
  perform tests.aop_cut(c, 200);
  perform tests.as_user(o); perform public.customer_upsert(c, '{"name": "قبل"}'); perform tests.aop_cut(c, 110);
  perform tests.as_user(o); perform public.import_items_apply(c, tests.ii_rows(2000)); perform tests.aop_cut(c, 100);
  for n in 1 .. 49 loop perform tests.as_user(o); perform public.customer_upsert(c, jsonb_build_object('name', 'بعد ' || n)); perform tests.aop_cut(c, 50 - n); end loop;
  return next ok((select max(k) from (select count(*) as k from audit.log where company_id = c group by occurred_at) x) > 12000, 'the import wrote more than 12,000 rows');
  a := tests.aud_reader(c, 'aud06r@x.test', array['inventory.cost.view']); perform tests.aop_cut(c, 0);
  analyze audit.log;   -- as in production: a table the planner thinks empty (every test is rolled back) is read by any index, thousands of times here
  foreach who in array array[o, a] loop
    foreach lim in array array[50, 49, 200] loop
      v := array(select concat_ws(' ', e ->> 'action', e ->> 'table_name') from tests.aud_walk(who, c, jsonb_build_object('view', 'operations', 'limit', lim, 'to', now() - interval '30 seconds', 'from', now() - interval '111 minutes')) e);
      return next is((cardinality(v), cardinality(array_positions(v, 'insert customers')), array_positions(v, 'import_items_apply import_jobs')), (51, 50, array[50]),
                     format('%s, %s a page: fifty customers and one import, in its place, once', case when who = o then 'the owner' else 'without the cost right' end, lim));
    end loop;
  end loop;
  return next is((select count(distinct e ->> 'first_id')::int from tests.aud_walk(o, c, '{"view": "operations", "limit": 7}') e), (select count(*)::int from tests.aud_walk(o, c, '{"view": "operations", "limit": 7}') e), 'seven a page: none twice');
end $$;

create or replace function tests.test_aud_07_large_and_hidden()
returns setof text language plpgsql as $$
declare c uuid; o uuid := tests.create_user('aud07@x.test'); o2 uuid; a uuid; lim int; who uuid; v text[];
begin
  c := tests.create_company_fixture(o, 1); perform tests.as_postgres();
  o2 := tests.create_user('aud07b@x.test'); perform tests.add_member(c, o2, 'accountant', null);
  a := tests.aud_reader(c, 'aud07r@x.test', array['inventory.cost.view']);
  delete from audit.log where company_id = c;
  -- from the latest: a huge one, two small, a huge hidden one, two members in one moment (their rows interleaved), an old one
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id) select c, o, now() - interval '1 min', 'insert', 'items', gen_random_uuid() from generate_series(1, 4600);
  perform tests.aop_row(c, o, 1, 'import_items_apply', 'import_jobs', 'H1'); perform tests.aop_row(c, o, 2, 'stock_count_post', 'stock_counts', 'S1'); perform tests.aop_row(c, o, 3, 'stock_count_post', 'stock_counts', 'S2');
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id) select c, o, now() - interval '4 min', 'insert', case when g = 1 then 'purchase_invoice_lines' else 'items' end, gen_random_uuid() from generate_series(1, 4600) g;
  perform tests.aop_row(c, o, 4, 'purchase_invoice_post', 'purchase_invoices', 'X1');
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, document_number)
  select c, case when g % 2 = 0 then o else o2 end, now() - interval '5 min', case when g > 4 then 'stock_count_post' else 'insert' end, case when g > 4 then 'stock_counts' else 'stock_moves' end, gen_random_uuid(), case when g > 4 then 'T' || g end from generate_series(1, 6) g;
  perform tests.aop_row(c, o, 6, 'stock_count_post', 'stock_counts', 'OLD');
  analyze audit.log;   -- as in production: a table the planner thinks empty (every test is rolled back) is read by any index, thousands of times here
  -- an upload of a till that only left documents to review
  perform tests.aop_row(c, o, 7, 'insert', 'sync_batches'); perform tests.aop_row(c, o, 7, 'insert', 'sync_issues');
  return next is((select array_agg(concat_ws(' ', e ->> 'action', e ->> 'table_name')) from tests.aud_walk(o, c, jsonb_build_object('view', 'operations', 'to', now() - interval '390 seconds')) e), array['insert sync_issues'], 'L1: an upload that only left documents to review has its line');
  perform tests.as_postgres();
  delete from audit.log where company_id = c and table_name in ('sync_batches', 'sync_issues');
  foreach lim in array array[1, 2, 3, 4, 50] loop
    v := array(select e ->> 'document_number' from tests.aud_walk(o, c, jsonb_build_object('view', 'operations', 'limit', lim)) e);
    return next is(v, array['H1', 'S1', 'S2', 'X1', 'T6', 'T5', 'OLD'], 'the owner, ' || lim || ' a page');
    v := array(select e ->> 'document_number' from tests.aud_walk(a, c, jsonb_build_object('view', 'operations', 'limit', lim)) e);
    return next is(v, array['H1', 'S1', 'S2', 'T6', 'T5', 'OLD'], 'without the cost right, ' || lim || ' a page');
  end loop;
end $$;
