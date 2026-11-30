-- T002 final review S3: ledger invariants over EVERY posted / reversed entry in the database.
-- runtests() rolls each test function back, so at the end of the suite the tables hold only what the bundle itself
-- committed (nothing). The check therefore runs twice:
--  * tests.teardown_ledger_invariants: pgTAP runs every teardown_* function after EACH test, inside that test's savepoint,
--    so the invariants are asserted against whatever every single test has posted (engine, vouchers, opening, year close);
--  * tests.test_zzz_ledger_invariants: the last test by name, the state at the end of the suite.
-- Excluded: entries numbered 'T-…', fixtures that tests write straight into the tables as postgres to exercise the
-- database's own guards (e.g. an unbalanced entry the deferred check must catch).

create or replace function tests.ledger_invariants()
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    select l.entry_id, l.branch_id
                      from public.journal_lines l
                      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                     where e.status in ('posted', 'reversed') and e.number not like 'T-%'
                     group by l.entry_id, l.branch_id
                    having sum(l.debit) <> sum(l.credit)) x), 0,
    'ledger: every (entry, branch) nets to zero in base');
  return next is((select count(*)::int from (
                    select e.id
                      from public.journal_entries e
                      left join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
                     where e.status in ('posted', 'reversed') and e.number not like 'T-%'
                     group by e.id
                    having count(l.id) < 2 or sum(l.debit) <> sum(l.credit)) x), 0,
    'ledger: every entry has two lines or more and balances in total');
  return next is((select count(*)::int
                    from public.journal_lines l
                    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
                    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where e.number not like 'T-%'
                     and (a.system_key is not distinct from 'interbranch') <> (l.counterparty_branch_id is not null)), 0,
    'ledger: every line on the interbranch account has a counterparty branch, and no other line does');
end $$;

create or replace function tests.teardown_ledger_invariants()
returns setof text language plpgsql as $$
begin
  return query select * from tests.ledger_invariants();
end $$;

create or replace function tests.test_zzz_ledger_invariants()
returns setof text language plpgsql as $$
begin
  return query select * from tests.ledger_invariants();
end $$;
