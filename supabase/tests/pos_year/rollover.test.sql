-- The till in a year the company does not have yet (migration 20270202000005): first_open_date makes the next year as a web document does.
-- The tests do not wait for 1 January: the company's only year becomes the year before, so this year is the one that is missing, and the device's clock says
-- 1 January of it. Two tills at one moment are in scripts/db-concurrency.sh, section 42.
-- Helpers: pos/sync.test.sql and pos/server_fixes.test.sql (tests.pos_*), pos/shifts.test.sql (tests.pos_shift), accounting/journals.test.sql (tests.jv_today).

-- the company's only year becomes the one p_back years ago; its terminals are old enough for any date below
create or replace function tests.py_back(r jsonb, p_back int)
returns void language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); y int;
begin
  perform tests.as_postgres();
  delete from public.fiscal_years where company_id = c and start_date <> (select max(start_date) from public.fiscal_years where company_id = c);
  y := extract(year from tests.jv_today())::int - p_back;
  update public.fiscal_periods set start_date = make_date(y, extract(month from start_date)::int, 1),
         end_date = (make_date(y, extract(month from start_date)::int, 1) + interval '1 month' - interval '1 day')::date where company_id = c;
  update public.fiscal_years set start_date = make_date(y, 1, 1), end_date = make_date(y, 12, 31) where company_id = c;
  update public.pos_terminals set approved_at = now() - interval '800 days' where company_id = c;
end $$;
-- noon in Khartoum of a day of this year (p_y 0) or the year before (-1)
create or replace function tests.py_at(p_y int, p_m int, p_d int) returns timestamptz language sql stable as $$
  select (make_date(extract(year from tests.jv_today())::int + p_y, p_m, p_d) + time '12:00') at time zone 'Africa/Khartoum' $$;
create or replace function tests.py_sale(r jsonb, p_n int, p_at timestamptz, p_extra jsonb default '{}'::jsonb) returns jsonb language sql as $$
  select tests.pos_inv(r, 't1', p_n, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100, null, jsonb_build_object('client_created_at', p_at) || p_extra) $$;
-- the company's years: first day/number of periods
create or replace function tests.py_years(r jsonb) returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select string_agg(f.start_date || '/' || (select count(*) from public.fiscal_periods p where p.fiscal_year_id = f.id), ' ' order by f.start_date) from public.fiscal_years f where f.company_id = tests.tr_k(r, 'company'));
end $$;
create or replace function tests.py_date(p_inv jsonb) returns date language sql as $$ select invoice_date from public.sales_invoices where id = (p_inv ->> 'client_uuid')::uuid $$;

create or replace function tests.test_py_01_first_day()
returns setof text language plpgsql as $$
declare r jsonb; o jsonb; i jsonb; s jsonb; j1 date := (tests.py_at(0, 1, 1) at time zone 'Africa/Khartoum')::date; both_ text := (j1 - interval '1 year')::date || '/12 ' || j1 || '/12'; one_ text := (j1 - interval '1 year')::date || '/12';
begin
  -- a sale
  r := tests.pos_new('py01a@x.test'); perform tests.py_back(r, 1);
  -- a sale of 31 December uploaded after it needs no new year
  i := tests.py_sale(r, 1, tests.py_at(-1, 12, 31)); o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is((tests.pos_st(o), tests.py_date(i), tests.py_years(r)), ('posted'::text, j1 - 1, one_), 'a sale of 31 December uploaded in January: on its own day, and no year is made');
  i := tests.py_sale(r, 2, tests.py_at(0, 1, 1)); o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o), 'posted', 'the first sale of the year: posted');
  return next is(o -> 'results' -> 0 -> 'warnings', '[]'::jsonb, '... with nothing to review');
  return next is((tests.py_date(i), tests.py_years(r)), (j1, both_), '... on its own day; the year is made with its twelve periods');
  i := tests.py_sale(r, 3, tests.py_at(0, 1, 1)); o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is((tests.pos_st(o), tests.py_years(r)), ('posted'::text, both_), 'the next sale: no other year');
  -- a drawer movement, and a shift's difference, each the first document of the year
  r := tests.pos_new('py01b@x.test'); perform tests.py_back(r, 1);
  s := tests.pos_shift(r, 't1', 500, jsonb_build_object('opened_at', tests.py_at(0, 1, 1)));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'cash_movement', tests.pos_move(s, 'out', 50, tests.tr_k(r, 'exp'))));
  return next is((tests.pos_st(o), tests.py_years(r)), ('posted posted'::text, both_), 'a drawer movement: posted, the year is made');
  r := tests.pos_new('py01c@x.test'); perform tests.py_back(r, 1);
  s := tests.pos_shift(r, 't1', 500, jsonb_build_object('opened_at', tests.py_at(0, 1, 1)));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'shift_close', tests.pos_close(s, 450)));
  return next is((tests.pos_st(o), tests.py_years(r)), ('posted posted'::text, both_), 'a shift closed 50 short: posted, the year is made');
  return next is((select e.entry_date from public.pos_shifts h join public.journal_entries e on e.id = h.over_short_entry_id where h.id = (s ->> 'client_uuid')::uuid), j1, '... its entry on the first day');
  -- asked directly, as for a sale that a stock count or an opening moves to a later day
  r := tests.pos_new('py01d@x.test'); perform tests.py_back(r, 1);
  return next is((private.first_open_date(tests.tr_k(r, 'company'), j1), tests.py_years(r)), (j1, both_), 'first_open_date itself: the day, and the year is made');
end $$;

create or replace function tests.test_py_02_rejected_before()
returns setof text language plpgsql as $$
declare r jsonb := tests.pos_new('py02@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb := tests.py_sale(r, 1, tests.py_at(0, 1, 1)); o jsonb; q uuid; j1 date := (tests.py_at(0, 1, 1) at time zone 'Africa/Khartoum')::date;
begin
  -- the last year ends a year too early: refused as ever, which is also how the sales rejected before this migration stand on the board
  perform tests.py_back(r, 2);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0;
  return next is((o ->> 'status', o ->> 'error_code', o -> 'error_detail'), ('rejected'::text, 'PERIOD_CLOSED'::text, jsonb_build_object('date', j1, 'reason', 'no_open_period')), 'the last year is not the one before: refused PERIOD_CLOSED as before');
  return next is(tests.py_years(r), (j1 - interval '2 years')::date || '/12', '... and no year is made');
  q := (o ->> 'issue_id')::uuid;
  return next is((select (x.kind, x.status, x.error_code)::text from public.sync_issues x where x.id = q), '(rejected,open,PERIOD_CLOSED)', 'it waits on the review board');
  perform tests.py_back(r, 1);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0;
  return next is((o ->> 'status', (o ->> 'issue_id')::uuid, tests.py_date(i)), ('rejected'::text, q, null::date), 'sent again by the till: still the same open issue, it does not replay by itself');
  perform tests.as_user(tests.tr_k(r, 'user')); o := public.sync_issue_resolve(c, q, 'retry', null, null); perform tests.as_postgres();
  return next is((o ->> 'status', tests.py_date(i)), ('resolved'::text, j1), 'retried from the board: posted on its own day');
  return next is(tests.py_years(r), (j1 - interval '1 year')::date || '/12 ' || j1 || '/12', '... and the retry made the year');
end $$;

create or replace function tests.test_py_03_closed_periods()
returns setof text language plpgsql as $$
declare r jsonb := tests.pos_new('py03@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; j1 date := (tests.py_at(0, 1, 1) at time zone 'Africa/Khartoum')::date; one_ text := (j1 - interval '1 year')::date || '/12';
begin
  perform tests.py_back(r, 1);
  -- December is closed and the new year is not there: a sale of December is refused as before and makes no year
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and end_date = j1 - 1;
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', tests.py_sale(r, 1, tests.py_at(-1, 12, 31)))) -> 'results' -> 0;
  return next is((o ->> 'status', o ->> 'error_code', tests.py_years(r)), ('rejected'::text, 'PERIOD_CLOSED'::text, one_), 'a sale of a closed December, no new year yet: refused as before');
  -- the new year is there and its January is closed: the first open day after it, said as before
  perform private.ensure_fiscal_year(c, j1); update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date = j1;
  o := private.pos_doc_date(c, tests.py_at(0, 1, 1));
  return next is(o, jsonb_build_object('date', j1 + 31, 'warnings', jsonb_build_array(jsonb_build_object('code', 'POSTED_IN_LATER_PERIOD', 'detail', jsonb_build_object('device_date', j1, 'posted_date', j1 + 31)))), 'a closed January: the first of February, POSTED_IN_LATER_PERIOD, as before');
  -- the whole new year closed: refused, and the year after it is not made
  perform tests.as_postgres();
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and status = 'open' and start_date > j1;
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', tests.py_sale(r, 3, tests.py_at(0, 1, 1)))) -> 'results' -> 0;
  return next is((o ->> 'error_code', tests.py_years(r)), ('PERIOD_CLOSED'::text, one_ || ' ' || j1 || '/12'), 'every period closed: refused, no third year');
  return next is((select string_agg(p.proname || ' ' || p.provolatile::text || p.prosecdef || array_to_string(p.proconfig, ',') || has_function_privilege('authenticated', p.oid, 'execute') || has_function_privilege('anon', p.oid, 'execute') || has_function_privilege('service_role', p.oid, 'execute'), ' | ' order by p.proname)
      from pg_proc p where p.pronamespace = 'private'::regnamespace and p.proname in ('first_open_date', 'pos_doc_date')),
    'first_open_date vtruesearch_path=""falsefalsefalse | pos_doc_date vtruesearch_path=""falsefalsefalse', 'security, settings and rights as they were; both can write now');
end $$;
