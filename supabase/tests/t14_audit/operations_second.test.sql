-- T014-5 (migration 20270128000002), after its second review.
--   aud_08 the same call eight times in one session, by four readers and nine filters, at the size where the sixth call took 9 to 40 s (F3)
--   aud_09 for every kind, the filter gives the lines the whole list has of it, for four readers: a till's sign of life leads nothing and is no candidate (F1); its cost (F2)
--   aud_10 a supplier's line inside the draft lines of an entry (N1)
--   aud_11 what the review's mutants showed untested: every document of suppliers, a restricted opening's whole operation, the undoing of a supplier's voucher (T1)
-- Helpers: helpers.test.sql (aud_*), operations.test.sql (aop_*), purchases_payments (ppay_*).

create or replace function tests.test_aud_08_eight_calls()
returns setof text language plpgsql as $$
declare c uuid; o uuid := tests.create_user('aud08@x.test'); who jsonb; k text; f jsonb; i int; t timestamptz; ms numeric[]; x uuid; m uuid := gen_random_uuid();
begin
  c := tests.create_company_fixture(o, 1); perform tests.as_postgres();
  who := jsonb_build_object('the owner', o);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values
    (c, 'external_accountant', 'inventory.cost.view', false), (c, 'external_accountant', 'hr.payroll.view', true),
    (c, 'accountant', 'hr.payroll.view', false), (c, 'accountant', 'hr.advances.manage', false), (c, 'accountant', 'audit.view', true),
    (c, 'hr', 'audit.view', true), (c, 'hr', 'inventory.cost.view', false), (c, 'hr', 'hr.payroll.view', false), (c, 'hr', 'hr.advances.manage', false);
  foreach k in array array['external_accountant', 'accountant', 'hr'] loop
    x := tests.create_user(k || '.aud08@x.test'); perform tests.add_member(c, x, k, null); who := who || jsonb_build_object(k, x);
  end loop;
  -- 6,000 purchases of ten rows, 3,000 salaries and 3,000 pictures of purchases
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, document_number, new_data)
  select c, m, now() - g * interval '80 min', case n when 10 then 'purchase_invoice_post' else 'insert' end,
         (array['stock_moves', 'purchase_invoice_lines', 'journal_lines', 'batches', 'stock_balances', 'stock_moves', 'stock_moves', 'purchase_invoices', 'stock_moves', 'purchase_invoices'])[n], gen_random_uuid(),
         case n when 10 then 'PUR-' || lpad(g::text, 6, '0') end, jsonb_build_object('entry_id', gen_random_uuid()) from generate_series(1, 6000) g, generate_series(1, 10) n;
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, new_data)
  select c, o, now() - g * interval '81 min', 'insert', 'employee_salary', gen_random_uuid(), '{"basic": 1}'::jsonb from generate_series(1, 3000) g
  union all select c, o, now() - g * interval '79 min', 'document_attachment_add', 'document_attachments', gen_random_uuid(), '{"document_type": "purchase_invoice"}' from generate_series(1, 3000) g;
  -- other companies: it is among many that a plan made for any company went wrong
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, new_data)
  select md5('co' || g)::uuid, o, now() - n * interval '37 min', 'insert', (array['purchase_invoices', 'items', 'sales_invoices', 'employee_advances', 'stock_moves'])[1 + n % 5], md5(g || ':' || n)::uuid, '{}'::jsonb
    from generate_series(1, 1500) g, generate_series(1, 60) n;
  analyze audit.log;
  return next ok((select 'plan_cache_mode=force_custom_plan' = any (proconfig) from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure), 'every call is planned for its own filters and rights');
  for k, x in select key, value::uuid from jsonb_each_text(who) order by 1 loop
    foreach f in array array['{}', '{"number": "PUR-"}', '{"number": "ZZZ-"}', '{"table_name": "employee_salary"}', '{"table_name": "document_attachments"}', '{"table_name": "purchase_invoices"}',
                             '{"table_name": "journal_entries"}', '{"view": null}', '{"view": null, "table_name": "purchase_invoices"}']::jsonb[] loop
      ms := '{}'; perform tests.as_user(x);
      for i in 1 .. 8 loop
        t := clock_timestamp(); perform public.audit_log_list(c, '{"view": "operations"}'::jsonb || f);
        ms := ms || round(extract(epoch from clock_timestamp() - t)::numeric * 1000);
        exit when ms[i] > 5000;    -- slow already: the others would only take the suite's time
      end loop;
      -- a wide margin for a loaded machine: what it guards against is hundreds of times
      return next ok(greatest(ms[6], ms[7], ms[8]) < 1500 and cardinality(ms) = 8, format('%s %s: %s ms', k, f, array_to_string(ms, ' ')));
    end loop;
  end loop;
end $$;

create or replace function tests.test_aud_09_every_type()
returns setof text language plpgsql as $$
declare r jsonb := tests.aop_world('aud09@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); who jsonb; k text; x uuid; t text; al jsonb[]; whole text[]; filt text[]; bad text[]; n int; seen int; ts text[]; d timestamptz;
  life constant jsonb := '{"name": "T", "last_seen_at": "a"}'; later constant jsonb := '{"name": "T", "last_seen_at": "b"}';
begin
  perform tests.as_postgres();
  who := jsonb_build_object('the owner', o);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values
    (c, 'accountant', 'inventory.cost.view', true), (c, 'accountant', 'hr.payroll.view', false), (c, 'accountant', 'hr.advances.manage', false), (c, 'accountant', 'audit.view', true),
    (c, 'hr', 'audit.view', true), (c, 'hr', 'inventory.cost.view', false), (c, 'hr', 'hr.payroll.view', true)
    on conflict (company_id, role_code, permission) do update set granted = excluded.granted;
  who := who || jsonb_build_object('without cost, payroll, advances', r ->> 'aud', 'without payroll', r ->> 'acc_u');
  x := tests.create_user('hr.aud09@x.test'); perform tests.add_member(c, x, 'hr', null); who := who || jsonb_build_object('without cost', x);
  -- tills: signs of life alone, beside an upload that left documents to review, beside one that made a sale, beside a real change; an invitation's marks
  for n in 1 .. 130 loop perform tests.aop_row(c, o, 300 + n, 'update', 'pos_terminals', null, life, later); end loop;
  for n in 1 .. 4 loop
    perform tests.aop_row(c, o, 200 + n, 'update', 'pos_terminals', null, life, later); perform tests.aop_row(c, o, 200 + n, 'insert', 'sync_batches'); perform tests.aop_row(c, o, 200 + n, 'insert', 'sync_issues');
    perform tests.aop_row(c, o, 210 + n, 'update', 'pos_terminals', null, life, later); perform tests.aop_row(c, o, 210 + n, 'insert', 'sync_issues'); perform tests.aop_row(c, o, 210 + n, 'sales_invoice_post', 'sales_invoices', 'POS-' || n);
    perform tests.aop_row(c, o, 500 + n, 'update', 'pos_terminals', null, life, '{"name": "U"}');
    perform tests.aop_row(c, o, 220 + n, 'update', 'company_members', null, '{"invite_opened_at": 1}', '{"invite_opened_at": 2}');
  end loop;
  -- one operation of every kind of table beside every hidden or lesser row, and alone
  ts := array(select distinct tgrelid::regclass::text from pg_trigger where tgname like 'audit_%' and not tgisinternal order by 1);
  n := 600;
  foreach t in array ts loop
    n := n + 3;
    perform tests.aop_row(c, o, n, 'insert', t, null, null, '{"document_type": "sales_invoice"}');
    perform tests.aop_row(c, o, n + 1, 'insert', t, null, null, '{"document_type": "purchase_invoice"}'); perform tests.aop_row(c, o, n + 1, 'insert', 'employee_salary'); perform tests.aop_row(c, o, n + 1, 'insert', 'employee_identity', null, null, jsonb_build_object('employee_id', gen_random_uuid()));
    perform tests.aop_row(c, o, n + 2, t || '_event', t, 'N-' || n, null, '{"document_type": "sales_invoice"}'); perform tests.aop_row(c, o, n + 2, 'insert', 'accounts');
    -- the entry of the purchase invoice carries cost: the owner's lines are led by it, a reader without the right has the plain change
    perform tests.aop_row(c, o, n + 2.5, 'insert', t); perform tests.aop_row(c, o, n + 2.5, 'post', 'journal_entries', null, null, '{}', (select e.id from public.journal_entries e where e.company_id = c and e.source_type = 'purchase_invoice' limit 1));
  end loop;
  analyze audit.log;
  for k, x in select key, value::uuid from jsonb_each_text(who) order by 1 loop
    al := array(select e from tests.aud_walk(x, c, '{"view": "operations", "limit": 50}') e);
    bad := '{}'; seen := 0;
    foreach t in array ts || array['no_such_table'] loop
      whole := array(select e ->> 'id' from unnest(al) e where e ->> 'table_name' = t or exists (select 1 from jsonb_array_elements(e -> 'documents') y where y ->> 'table_name' = t) order by 1);
      filt := array(select e ->> 'id' from tests.aud_walk(x, c, jsonb_build_object('view', 'operations', 'limit', 50, 'table_name', t)) e order by 1);
      if whole is distinct from filt then bad := bad || format('%s: %s in the list, %s with the filter', t, cardinality(whole), cardinality(filt)); end if;
      seen := seen + cardinality(whole);
    end loop;
    return next is(bad, '{}'::text[], format('%s: every kind, the same lines (%s of %s)', k, seen, cardinality(al)));
  end loop;
  return next is((select count(*)::int from tests.aud_walk(o, c, '{"view": "operations", "table_name": "sync_issues"}') e where e ->> 'action' = 'insert' and e ->> 'table_name' = 'sync_issues') >= 4, true, 'F1: the uploads that left documents to review');
  -- F2: 20,000 signs of life and one change of a till's name
  perform tests.as_postgres();
  insert into audit.log (company_id, user_id, occurred_at, action, table_name, record_id, old_data, new_data) select c, o, now() - interval '40 days' - g * interval '20 min', 'update', 'pos_terminals', gen_random_uuid(), life, later from generate_series(1, 20000) g;
  perform tests.aop_row(c, o, 60 * 24 * 400, 'update', 'pos_terminals', null, '{"name": "a"}', '{"name": "b"}');
  analyze audit.log; perform tests.as_user(o); d := clock_timestamp();
  return next is((select max(e ->> 'occurred_at')::timestamptz from jsonb_array_elements(public.audit_log_list(c, jsonb_build_object('view', 'operations', 'table_name', 'pos_terminals', 'to', now() - interval '39 days')) -> 'items') e), now() - interval '400 days', 'F2: the change behind 20,000 signs of life');
  return next ok(clock_timestamp() - d < interval '3 seconds', 'F2: found in ' || round(extract(epoch from clock_timestamp() - d) * 1000) || ' ms');
end $$;

create or replace function tests.test_aud_10_draft_lines()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('aud10@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); a uuid; s uuid := tests.ppay_sup(r, 'مورد'); e uuid; e2 uuid; v text; n int;
  acc constant text := '2112';
begin
  a := tests.aud_reader(c, 'aud10r@x.test', array['inventory.cost.view']);
  perform tests.as_user(o);
  e := (public.journal_save_draft(c, jsonb_build_object('entry_date', r ->> 'today', 'branch_id', r ->> 'main', 'lines', jsonb_build_array(
          jsonb_build_object('account_id', (select id from public.accounts where company_id = c and code = '1111'), 'debit', 71234),
          jsonb_build_object('account_id', (select id from public.accounts where company_id = c and code = acc), 'credit', 71234, 'party_type', 'supplier', 'party_id', s)))) ->> 'id')::uuid;
  perform public.journal_post(c, e);
  e2 := (public.journal_save_draft(c, jsonb_build_object('entry_date', r ->> 'today', 'branch_id', r ->> 'main', 'lines', jsonb_build_array(
          jsonb_build_object('account_id', (select id from public.accounts where company_id = c and code = '1111'), 'debit', 5005, 'memo', 'plain'),
          jsonb_build_object('account_id', (select id from public.accounts where company_id = c and code = '3111'), 'credit', 5005)))) ->> 'id')::uuid;
  v := (select string_agg(x::text, '') from tests.aud_walk(o, c, jsonb_build_object('record_id', e)) x);
  return next ok(strpos(v, s::text) > 0 and strpos(v, 'draft_lines') > 0, 'the owner reads the supplier in the draft lines');
  v := (select string_agg(x::text, '') from tests.aud_walk(a, c, jsonb_build_object('record_id', e)) x);
  n := (select count(*)::int from tests.aud_walk(a, c, jsonb_build_object('record_id', e)) x);
  return next ok(n >= 3, 'without the cost right: the rows of the entry are there');
  return next is((strpos(v, s::text), v ~ '"party_type": "supplier"', v ~ '"draft_lines": \['), (0, false, false), '... without its lines, in either image');
  v := (select string_agg(x::text, '') from tests.aud_walk(a, c, '{"view": "operations"}') x where x ->> 'record_id' = e::text);
  return next is((v is not null, strpos(v, s::text), v ~ '"draft_lines": \['), (true, 0, false), '... and as an operation');
  v := (select string_agg(x::text, '') from tests.aud_walk(a, c, jsonb_build_object('record_id', e2)) x);
  return next ok(v ~ '"draft_lines": \[' and strpos(v, '5005') > 0, 'an entry without a supplier: its draft lines as before');
  -- a party nobody has thought of is not shown either; a customer's and an employee's are
  perform tests.as_postgres(); delete from audit.log where company_id = c;
  perform tests.aop_row(c, o, m, 'update', 'journal_entries', 'JV-' || m, jsonb_build_object('draft_lines', jsonb_build_array(jsonb_build_object('party_type', p, 'credit', 1))), '{"draft_lines": null}') from (values (1, 'customer'), (2, 'employee'), (3, 'supplier'), (4, 'partner'), (5, null)) q(m, p);
  return next is(array(select x ->> 'document_number' from tests.aud_walk(a, c, '{}') x where x -> 'old_data' ? 'draft_lines' order by 1), array['JV-1', 'JV-2', 'JV-5'], 'the lines of customers, of employees and of nobody');
end $$;

create or replace function tests.test_aud_11_the_mutants()
returns setof text language plpgsql as $$
declare r jsonb := tests.ppay_new('aud11@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); a uuid; s uuid := tests.ppay_sup(r, 'مورد'); p jsonb; rev uuid; x text; e uuid; seen text[];
begin
  a := tests.aud_reader(c, 'aud11r@x.test', array['inventory.cost.view']);
  -- every document a supplier's payment can name, from the table that lists them
  perform tests.as_postgres();
  foreach x in array array(select document_type from private.settlement_sources where party_type = 'supplier') loop
    perform tests.aop_row(c, o, 5, 'insert', 'voucher_allocations', x, null, jsonb_build_object('document_type', x, 'amount', 1));
    return next is((select count(*)::int from tests.aud_walk(a, c, '{"table_name": "voucher_allocations"}') i where i ->> 'document_number' = x), 0, 'an allocation to a ' || x || ' is not listed');
  end loop;
  perform tests.as_postgres();
  foreach x in array array(select document_type from private.settlement_sources where party_type = 'customer') loop
    perform tests.aop_row(c, o, 5, 'insert', 'voucher_allocations', x, null, jsonb_build_object('document_type', x, 'amount', 1));
    return next is((select count(*)::int from tests.aud_walk(a, c, '{"table_name": "voucher_allocations"}') i where i ->> 'document_number' = x), 1, 'an allocation to a ' || x || ' is');
  end loop;
  -- a supplier's payment cancelled: its undoing entry too is reduced to the allowed keys
  perform tests.ppay_inv(r, s, 10, 100); p := tests.ppay_pay(r, 'user', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 400)); perform tests.aop_cut(c, 30);
  perform tests.as_user(o); perform public.voucher_cancel(c, (p ->> 'id')::uuid, 'خطأ'); perform tests.aop_cut(c, 20);
  rev := (select reversal_entry_id from public.vouchers where id = (p ->> 'id')::uuid);
  seen := array(select distinct k from tests.aud_walk(a, c, jsonb_build_object('record_id', rev)) i, jsonb_object_keys(case when jsonb_typeof(i -> 'new_data') = 'object' then i -> 'new_data' else '{}' end) k);
  return next ok(cardinality(seen) > 3 and not seen && array['total', 'description', 'source_type', 'source_id', 'reversal_of'], 'the undoing of a supplier''s payment: ' || array_to_string(seen, ' '));
  return next is((select count(*)::int from tests.aud_walk(a, c, '{"table_name": "journal_lines"}') i where i -> 'new_data' ?| array['debit', 'credit', 'amount_currency']
                    and exists (select 1 from public.journal_lines l where l.id = (i ->> 'record_id')::uuid and l.entry_id = rev)), 0, '... and no amount of its lines');
  -- a restricted opening (a line on an account that carries cost): the whole operation
  e := gen_random_uuid(); perform tests.as_postgres();
  perform tests.as_user(o);
  perform public.opening_balances_apply(c, jsonb_build_array(tests.ob_row('5111', 'debit', 98765)));
  perform tests.aop_cut(c, 10); perform tests.aop_row(c, o, 10, 'insert', 'accounts', null, null, '{"name_ar": "beside the opening"}');
  return next ok((select count(*) from tests.aud_walk(o, c, '{}') i where i ->> 'action' = 'opening_apply') = 1, 'the owner reads the opening');
  return next is((select count(*)::int from tests.aud_walk(a, c, '{}') i where i::text like '%beside the opening%' or i ->> 'action' = 'opening_apply'), 0, 'a restricted opening: nothing of the call that applied it');
end $$;
