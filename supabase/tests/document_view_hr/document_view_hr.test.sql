-- Migration 20270122000013 (T8-5): document_view of a payslip. A group of its own: with the sales documents it is over the bundle limit.
-- Helpers: hr_reports (tests.hrr_*), document_view (tests.dvw, tests.dvw_link).

-- ------------------------------------------------------------------ 04 payslips, one of them of an employee who moved to another branch since
create or replace function tests.test_dvw_04_payslip()
returns setof text language plpgsql as $$
declare r jsonb := tests.hrr_slip('dvw04@x.test'); c uuid := tests.hrr_k(r, 'company'); k text; x text; m jsonb; v_ok text := '';
begin
  perform tests.as_postgres();
  update public.employees set branch_id = tests.hrr_k(r, 'b') where id = tests.hrr_k(r, 'e1');   -- l1 was paid in the main branch
  foreach x in array array['l1', 'l3', 'ld'] loop
    foreach k in array array['user', 'hr', 'hrb', 'mgr', 'cs', 'acc', 'ext'] loop
      m := tests.dvw(c, tests.hrr_k(r, k), 'payslip', tests.hrr_k(r, x));
      return next is(m, tests.dvw_link(c, tests.hrr_k(r, k), 'payslip', tests.hrr_k(r, x)), format('dvw_04: %s for %s: as his link', x, k));
      if m ? 'ok' then v_ok := v_ok || ' ' || x || ':' || k; end if;
    end loop;
  end loop;
  return next ok(position(' l1:hr' in v_ok) > 0 and position('l1:hrb' in v_ok) = 0 and position('l3:hrb' in v_ok) > 0,
                 'dvw_04: the moved employee''s payslip stays with the branch that paid it (' || v_ok || ')');
  return next ok(position('ld:' in v_ok) = 0 and position(':cs' in v_ok) = 0 and position(':mgr' in v_ok) = 0, 'dvw_04: no draft run''s for anyone, none for a cashier or a branch manager');
  return next is(tests.dvw(c, tests.hrr_k(r, 'hr'), 'payslip', tests.hrr_k(r, 'ld')) -> 'detail' -> 'errors', '[{"field":"doc_id","code":"not_posted"}]'::jsonb, 'dvw_04: a draft run: not_posted');
  return next ok(position('778899' in tests.dvw(c, tests.hrr_k(r, 'hr'), 'payslip', tests.hrr_k(r, 'l1'))::text) = 0, 'dvw_04: no bank account on it');
end $$;
