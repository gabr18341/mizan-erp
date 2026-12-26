-- T014-5, security review: a reader without the payroll and advances rights gets no row of their entries, which name the employee and the amount.
--   aud_04 the payroll's entry, the advances' and the undoing of one, with their lines
-- A group of its own: the payroll's helpers and the inventory's do not fit one bundle. Helpers: t14_audit/helpers.test.sql, hr_cash_privacy (tests.hcp_new).

create or replace function tests.test_aud_04_payroll_entries()
returns setof text language plpgsql as $$
declare r jsonb := tests.hcp_new('aud04@x.test'); c uuid := tests.pay_k(r, 'company'); a uuid; e uuid[]; u uuid;
begin
  a := tests.aud_reader(c, 'aud04r@x.test', array['hr.payroll.view', 'hr.advances.manage']);
  e := array(select id from public.journal_entries where company_id = c and source_type in ('payroll_run', 'payroll_advance')
             union select unnest(array[v.journal_entry_id, v.reversal_entry_id]) from public.vouchers v join public.employee_advances x on x.voucher_id = v.id where v.company_id = c);
  return next ok(cardinality(array_remove(e, null)) >= 3 and (r ->> 'run_entry')::uuid = any (e), 'the payroll''s entry, the advances'' and the undoing of one');
  return next ok((select count(*) from tests.aud_walk(tests.pay_k(r, 'user'), c, '{"limit": 200}') i where (i ->> 'record_id')::uuid = any (e) or (i #>> '{new_data,entry_id}')::uuid = any (e)) > 0, 'the owner reads their rows');
  return next is((select count(*)::int from tests.aud_walk(a, c, '{"limit": 200}') i where (i ->> 'record_id')::uuid = any (e) or (i #>> '{new_data,entry_id}')::uuid = any (e)), 0, 'without the rights: no row of them');
  -- each right shows its own: the advances without the payroll, and the payroll (which holds the advances' instalments) with both
  a := tests.aud_reader(c, 'aud04b@x.test', array['hr.payroll.view']);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'external_accountant', 'hr.advances.manage', true);
  return next is(array(select distinct i ->> 'table_name' from tests.aud_walk(a, c, '{"limit": 200}') i where i ->> 'table_name' in ('employee_advances', 'payroll_runs', 'payroll_lines') order by 1), array['employee_advances'],
                 'with the advances'' right alone: the advances, and nothing of a payroll');
  a := tests.aud_reader(c, 'aud04c@x.test', array['hr.payroll.view', 'hr.advances.manage']);
  foreach u in array array[tests.uid_of(r, 'e1'), tests.uid_of(r, 'e2')] loop
    return next is((select count(*)::int from tests.aud_walk(a, c, '{"limit": 200, "table_name": "journal_lines"}') i where i::text like '%' || u || '%'), 0, 'no line names the employee');
  end loop;
end $$;
create or replace function tests.uid_of(r jsonb, k text) returns uuid language sql as $$ select (r ->> k)::uuid $$;
