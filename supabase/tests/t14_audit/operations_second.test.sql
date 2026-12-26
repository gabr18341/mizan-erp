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

