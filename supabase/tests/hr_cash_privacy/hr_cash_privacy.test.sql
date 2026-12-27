-- T005 Task 8b (migration 20270120000010): payroll pay vouchers and advance (employee) vouchers in the box are hidden from a caller without
-- hr.payroll.view (or hr.advances.manage for an advance voucher) at the voucher's branch; the box keeps its balances (owner decision 3,
-- 2026-12-12: «حجب سندات الرواتب و السلف في الصندوق عمن لا يملك صلاحية الرواتب»).
--   hcp_01..06 the roles cashier, branch_manager, accountant, hr, owner, accountant with hr.payroll.view withdrawn x the paths: the vouchers
--          table (list and detail), voucher_allocations, journal_entries / journal_lines (list and detail, the reversal of a cancelled
--          advance included), report_general_ledger on the box (one aggregated «رواتب وسلف» line per box per day, no party, no number),
--          report_cash_movement, the dashboard, audit_log_list, share_link_create, voucher_post / voucher_cancel (NOT_FOUND); the box balances
--          are the owner's for every role; an ordinary voucher is unchanged
--   hcp_07 the general ledger paged one row at a time through the aggregated line and ACROSS its cursor (fix round 1, I1: an ordinary
--          voucher on the next day comes after it): the pages are the full ledger; the page after the aggregated cursor opens at the owner's
--          balance and runs as the owner's
--   hcp_08 voucher_save_draft: an employee party needs hr.payroll.view or hr.advances.manage (party/not_allowed); a hidden draft = NOT_FOUND
--   hcp_09 hr.advances.manage without hr.payroll.view sees the advance vouchers, not the payroll pay voucher
--   hcp_10 (fix round 1, m3) a USD box: the aggregated line carries the NET USD amount; the USD balances are the owner's
-- Uses the hr_payroll helpers (tests.pay_new, pay_emp, pay_adv, pay_as, pay_ase, pay_err, pay_k); local helpers are not test_-prefixed.

-- a company (tests.pay_new) with: e1 (MAIN, 300,000) with an advance of 30,000 deducted by the run, e2 (MAIN, 200,000) with an advance of
-- 20,000 whose voucher is cancelled (a reversal entry), the run of this month approved and paid from the MAIN box (one pay voucher), and an
-- ordinary expense voucher of 5,000 from the same box. Keys added: e1, e2, av, av2, pv, ov, box_acc (the box's GL account), hid (the ids of
-- the three hidden vouchers and of their entries, the reversal included), ord (the expense voucher and its entry)
create or replace function tests.hcp_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.pay_new(p_email);
  c uuid := tests.pay_k(r, 'company');
  e1 uuid; e2 uuid; a1 uuid; a2 uuid; v_run uuid; v jsonb; av uuid; av2 uuid; pv uuid; ov uuid; v_cat uuid;
begin
  e1 := tests.pay_emp(r, 'أ', 'main', 300000);
  e2 := tests.pay_emp(r, 'ب', 'main', 200000);
  a1 := tests.pay_adv(r, e1, 30000, 1, (r ->> 'cm')::date);
  a2 := tests.pay_adv(r, e2, 20000, 1, (r ->> 'cm')::date);
  select voucher_id into av from public.employee_advances where id = a1;
  select voucher_id into av2 from public.employee_advances where id = a2;
  perform tests.pay_as(r, 'user', format('public.voucher_cancel(%L, %L, %L)', c, av2, 'سلفة خاطئة'));
  v_run := (tests.pay_as(r, 'hr', format('public.payroll_run_create(%L, %L, null)', c, r ->> 'cm')) ->> 'id')::uuid;
  perform tests.pay_as(r, 'acc', format('public.payroll_run_approve(%L, %L)', c, v_run));
  pv := (tests.pay_as(r, 'acc', format('public.payroll_run_pay(%L, %L, %L, null)', c, v_run, r ->> 'box')) ->> 'voucher_id')::uuid;
  select id into v_cat from public.accounts where company_id = c and code = '5222';
  ov := (tests.pay_as(r, 'user', format('public.voucher_save_draft(%L, %L)', c, jsonb_build_object('type', 'expense', 'cash_account_id', r ->> 'box',
           'category_account_id', v_cat, 'amount', 5000))) ->> 'id')::uuid;
  perform tests.pay_as(r, 'user', format('public.voucher_post(%L, %L)', c, ov));
  return r || jsonb_build_object('e1', e1, 'e2', e2, 'av', av, 'av2', av2, 'pv', pv, 'ov', ov,
    'box_acc', (select account_id from public.cash_accounts where id = (r ->> 'box')::uuid),
    'run_entry', (select entry_id from public.payroll_runs where id = v_run),
    'hid', (select jsonb_agg(x) from public.vouchers v cross join lateral unnest(array[v.id, v.journal_entry_id, v.reversal_entry_id]) x
             where v.id in (av, av2, pv) and x is not null),
    'ord', (select jsonb_build_array(v.id, v.journal_entry_id) from public.vouchers v where v.id = ov));
end $$;

create or replace function tests.hcp_ids(r jsonb, k text)
returns uuid[] language sql immutable as $$ select array(select (x #>> '{}')::uuid from jsonb_array_elements(r -> k) x) $$;

-- the general ledger of the box for this month (as the current claims)
create or replace function tests.hcp_gl_args(r jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('account_id', r ->> 'box_acc', 'branch_ids', jsonb_build_array(r ->> 'main'),
                            'from', r ->> 'cm', 'to', ((r ->> 'cm')::date + interval '1 month' - interval '1 day')::date) $$;

-- the matrix: p_reader = the role reads vouchers / the journal at all; p_hr = it also sees the payroll and advance vouchers;
-- p_override = hr.payroll.view is withdrawn from the accountant
create or replace function tests.hcp_matrix(p_tag text, p_role text, p_reader boolean, p_hr boolean, p_override boolean default false)
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hcp_new('hcp' || p_tag || '@x.test');
  c uuid := tests.pay_k(r, 'company');
  v_hid uuid[] := tests.hcp_ids(r, 'hid');
  v_ord uuid[] := tests.hcp_ids(r, 'ord');
  v_gl0 jsonb; v_cash0 jsonb; v_dash0 jsonb; v jsonb; v_err jsonb; v_txt text; v_n int;
  v_nums text[] := array(select number from public.vouchers where id = any (tests.hcp_ids(r, 'hid')) and number is not null);   -- read as postgres
  l text := 'hcp_' || p_tag || ' ' || p_role || ': ';
begin
  if p_override then
    insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'hr.payroll.view', false);
  end if;
  -- the owner's figures (he sees everything)
  v_gl0 := tests.pay_as(r, 'user', format('public.report_general_ledger(%L, %L)', c, tests.hcp_gl_args(r)));
  v_cash0 := tests.pay_as(r, 'user', format('public.report_cash_movement(%L, %L)', c, jsonb_build_object('from', r ->> 'cm', 'to', r ->> 'today')));
  v_dash0 := tests.pay_as(r, 'user', format('public.report_owner_dashboard(%L, %L)', c, '{}'));

  perform tests.as_user(tests.pay_k(r, p_role));
  -- 1. the vouchers table: the list and the detail of one voucher
  return next is((select count(*)::int from public.vouchers where id = any (v_hid)), case when p_reader and p_hr then 3 else 0 end,
                 l || 'vouchers: the payroll and advance vouchers');
  return next is((select count(*)::int from public.vouchers where id = (r ->> 'pv')::uuid), case when p_reader and p_hr then 1 else 0 end,
                 l || 'vouchers: the detail of the pay voucher');
  return next is((select count(*)::int from public.vouchers where id = v_ord[1]), case when p_reader then 1 else 0 end,
                 l || 'vouchers: the ordinary expense voucher is unchanged');
  return next is((select count(*)::int from public.voucher_allocations where voucher_id = any (v_hid)), 0, l || 'voucher_allocations: none');
  -- 2. the journal: entries (the reversal of the cancelled advance included) and lines
  return next is((select count(*)::int from public.journal_entries where id = any (v_hid)), case when p_reader and p_hr then 4 else 0 end,
                 l || 'journal_entries of the hidden vouchers (3 entries + 1 reversal)');
  return next is((select count(*)::int from public.journal_lines where entry_id = any (v_hid)) > 0, p_reader and p_hr,
                 l || 'journal_lines of the hidden vouchers');
  return next is((select count(*)::int from public.journal_entries where id = v_ord[2]), case when p_reader then 1 else 0 end,
                 l || 'journal_entries: the ordinary voucher''s entry is unchanged');
  -- fix round 1 (m5, brief item 3): the payroll approve entry (aggregated since Task 8) stays visible as is
  return next is((select count(*)::int from public.journal_entries where id = (r ->> 'run_entry')::uuid), case when p_reader then 1 else 0 end,
                 l || 'journal_entries: the payroll approve entry stays visible');
  return next is((select count(*)::int from public.journal_lines where entry_id = (r ->> 'run_entry')::uuid) > 0, p_reader,
                 l || 'journal_lines: the payroll approve entry''s lines stay visible');
  -- 3. the general ledger of the box
  v_err := tests.pay_err(format('select public.report_general_ledger(%L, %L)', c, tests.hcp_gl_args(r)));
  if v_err is null then
    v := public.report_general_ledger(c, tests.hcp_gl_args(r));
    return next is(v -> 'totals', v_gl0 -> 'totals', l || 'general ledger: the totals are the owner''s');
    return next is((v ->> 'closing_balance')::numeric, (v_gl0 ->> 'closing_balance')::numeric, l || 'general ledger: the closing balance is the owner''s');
    return next is((select sum((x ->> 'debit')::numeric - (x ->> 'credit')::numeric) from jsonb_array_elements(v -> 'rows') x),
                   (select sum((x ->> 'debit')::numeric - (x ->> 'credit')::numeric) from jsonb_array_elements(v_gl0 -> 'rows') x),
                   l || 'general ledger: the rows add up to the owner''s');
    return next is((select (array_agg(x ->> 'balance'))[jsonb_array_length(v -> 'rows')] from jsonb_array_elements(v -> 'rows') x),
                   (select (array_agg(x ->> 'balance'))[jsonb_array_length(v_gl0 -> 'rows')] from jsonb_array_elements(v_gl0 -> 'rows') x),
                   l || 'general ledger: the running balance ends where the owner''s does');
    if p_hr then
      return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x where (x ->> 'entry_id')::uuid = any (v_hid)), 4,
                     l || 'general ledger: the four box lines of the payroll and advance vouchers, one by one');
      return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x where x ? 'aggregated'), 0, l || 'general ledger: no aggregated line');
    else
      return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x where (x ->> 'entry_id')::uuid = any (v_hid)), 0,
                     l || 'general ledger: no line of a hidden voucher');
      return next is((select jsonb_agg(jsonb_build_object('entry_id', x -> 'entry_id', 'number', x -> 'number', 'description', x -> 'description',
                                                          'memo', x -> 'memo', 'party_id', x -> 'party_id', 'party_type', x -> 'party_type',
                                                          'debit', (x ->> 'debit')::numeric, 'credit', (x ->> 'credit')::numeric,
                                                          'aggregated', x -> 'aggregated', 'entry_date', x -> 'entry_date'))
                        from jsonb_array_elements(v -> 'rows') x where x ? 'aggregated'),
                     jsonb_build_array(jsonb_build_object('entry_id', null, 'number', null, 'description', 'رواتب وسلف', 'memo', null,
                                                          'party_id', null, 'party_type', null, 'debit', 20000, 'credit', 520000,
                                                          'aggregated', true, 'entry_date', r ->> 'today')),
                     l || 'general ledger: ONE aggregated line «رواتب وسلف» for the box and the day (Dr 20,000 reversal / Cr 30,000 + 20,000 + 470,000), no party, no number');
      return next ok(cardinality(v_nums) = 3 and not exists (select 1 from unnest(v_nums) n where strpos((v -> 'rows')::text, n) > 0),
                     l || 'general ledger: no hidden voucher number');
    end if;
    return next is((select count(*)::int from jsonb_array_elements(v -> 'rows') x where (x ->> 'entry_id')::uuid = v_ord[2]), 1,
                   l || 'general ledger: the ordinary voucher''s line is listed');
  else
    return next is(v_err ->> 'code', 'INSUFFICIENT_PERMISSION', l || 'general ledger is refused');
  end if;
  -- 4. the box statement (report_cash_movement): the same balances
  v_err := tests.pay_err(format('select public.report_cash_movement(%L, %L)', c, jsonb_build_object('from', r ->> 'cm', 'to', r ->> 'today')));
  if v_err is null then
    v := public.report_cash_movement(c, jsonb_build_object('from', r ->> 'cm', 'to', r ->> 'today'));
    return next is((select x from jsonb_array_elements(v -> 'rows') x where x ->> 'cash_account_id' = r ->> 'box'),
                   (select x from jsonb_array_elements(v_cash0 -> 'rows') x where x ->> 'cash_account_id' = r ->> 'box'),
                   l || 'cash movement: the box row is the owner''s');
  else
    return next is(v_err ->> 'code', 'INSUFFICIENT_PERMISSION', l || 'cash movement is refused');
  end if;
  -- 5. the dashboard: the same cash balances, no hidden voucher number
  v_err := tests.pay_err(format('select public.report_owner_dashboard(%L, %L)', c, '{}'));
  if v_err is null then
    v := public.report_owner_dashboard(c, '{}'::jsonb);
    if v ? 'cash_balances' then
      return next is(v -> 'cash_balances', v_dash0 -> 'cash_balances', l || 'dashboard: the cash balances are the owner''s');
    else
      return next ok(true, l || 'dashboard: no cash balances for this role');
    end if;
    v_txt := v::text;
    return next ok(not exists (select 1 from unnest(v_nums) n where strpos(v_txt, n) > 0),
                   l || 'dashboard: no hidden voucher number');
  else
    return next ok(v_err ->> 'code' is not null, l || 'dashboard is refused');
  end if;
  -- 6. audit_log_list: the rows of the hidden vouchers and of their entries / lines
  perform tests.as_postgres(); perform tests.audit_apart(c); perform tests.as_user(tests.pay_k(r, p_role));   -- the ordinary voucher was a call of its own
  v_err := tests.pay_err(format('select public.audit_log_list(%L, %L)', c, '{"limit": 200}'));
  if v_err is null then
    v := public.audit_log_list(c, '{"limit": 200}'::jsonb);
    v_n := (select count(*)::int from jsonb_array_elements(v -> 'items') x
             where (x ->> 'table_name' in ('vouchers', 'journal_entries') and (x ->> 'record_id')::uuid = any (v_hid))
                or (x ->> 'table_name' = 'journal_lines' and (coalesce(x -> 'new_data', x -> 'old_data') ->> 'entry_id')::uuid = any (v_hid)));
    return next is(v_n > 0, p_hr, l || 'audit_log_list: the rows of the hidden vouchers and entries');
    v := public.audit_log_list(c, jsonb_build_object('record_id', r ->> 'pv'));
    return next is(jsonb_array_length(v -> 'items') > 0, p_hr, l || 'audit_log_list: asked by the pay voucher''s id');
    v := public.audit_log_list(c, jsonb_build_object('record_id', v_ord[1]));
    return next ok(jsonb_array_length(v -> 'items') > 0, l || 'audit_log_list: the ordinary voucher''s rows are listed');
  else
    return next is(v_err ->> 'code', 'INSUFFICIENT_PERMISSION', l || 'audit_log_list is refused');
  end if;
  -- 7. share links: a payroll / advance voucher is no shareable document
  return next is(tests.pay_err(format('select public.share_link_create(%L, %L, %L)', c, 'customer_receipt', r ->> 'pv')) ->> 'code', 'NOT_FOUND',
                 l || 'share_link_create on the pay voucher = NOT_FOUND');
  -- 8. the voucher RPCs: a hidden voucher is not found (nothing is changed)
  if not p_hr then
    return next is(tests.pay_err(format('select public.voucher_cancel(%L, %L, %L)', c, r ->> 'av', 'x')) ->> 'code', 'NOT_FOUND',
                   l || 'voucher_cancel on the advance voucher = NOT_FOUND');
    return next is(tests.pay_err(format('select public.voucher_cancel(%L, %L, %L)', c, r ->> 'pv', 'x')) ->> 'code', 'NOT_FOUND',
                   l || 'voucher_cancel on the pay voucher = NOT_FOUND');
    return next is(tests.pay_err(format('select public.voucher_post(%L, %L)', c, r ->> 'pv')) ->> 'code', 'NOT_FOUND',
                   l || 'voucher_post on the pay voucher = NOT_FOUND');
    -- (voucher_save_draft asks the type's permission before it reads any voucher: a role without cash.vouchers.post stops there)
    return next is(tests.pay_err(format('select public.voucher_save_draft(%L, %L)', c, jsonb_build_object('id', r ->> 'av', 'type', 'payment')))
                   ->> 'code', case when p_reader and p_role = 'acc' then 'NOT_FOUND' else 'INSUFFICIENT_PERMISSION' end,
                   l || 'voucher_save_draft on the advance voucher = NOT_FOUND (with cash.vouchers.post)');
  end if;
  perform tests.as_postgres();
  return next is((select status from public.vouchers where id = (r ->> 'pv')::uuid) || ':' || (select status from public.vouchers where id = (r ->> 'av')::uuid),
                 'posted:posted', l || 'the hidden vouchers are untouched');
end $$;

create or replace function tests.test_hcp_01_cashier()
returns setof text language plpgsql as $$ begin return query select * from tests.hcp_matrix('01', 'cs', false, false); end $$;
create or replace function tests.test_hcp_02_branch_manager()
returns setof text language plpgsql as $$ begin return query select * from tests.hcp_matrix('02', 'mgr', true, false); end $$;
create or replace function tests.test_hcp_03_accountant()
returns setof text language plpgsql as $$ begin return query select * from tests.hcp_matrix('03', 'acc', true, true); end $$;
create or replace function tests.test_hcp_04_hr()
returns setof text language plpgsql as $$ begin return query select * from tests.hcp_matrix('04', 'hr', false, true); end $$;
create or replace function tests.test_hcp_05_owner()
returns setof text language plpgsql as $$ begin return query select * from tests.hcp_matrix('05', 'user', true, true); end $$;
create or replace function tests.test_hcp_06_accountant_withdrawn()
returns setof text language plpgsql as $$ begin return query select * from tests.hcp_matrix('06', 'acc', true, false, true); end $$;

-- ------------------------------------------------------------------ hcp_07 paging through and across the aggregated line
create or replace function tests.test_hcp_07_ledger_paging()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hcp_new('hcp07@x.test');
  c uuid := tests.pay_k(r, 'company');
  v_d date := (r ->> 'today')::date + 1;   -- the next day: after every hidden line (all dated today)
  v_y int; v_fy uuid; v_ov2 uuid; v_args jsonb; v_own jsonb; v_all jsonb; v jsonb; v_rows jsonb := '[]'::jsonb; v_after jsonb := null;
  v_pages int := 0; v_prev jsonb := null; v_cross jsonb := null; v_own_before numeric; v_own_row numeric;
begin
  -- the fiscal year of the next day (31 December: the next year)
  if not exists (select 1 from public.fiscal_periods where company_id = c and v_d between start_date and end_date) then
    v_y := extract(year from v_d)::int;
    insert into public.fiscal_years (company_id, start_date, end_date) values (c, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select c, v_fy, (make_date(v_y, 1, 1) + make_interval(months => g.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => g.n + 1))::date - 1)
      from generate_series(0, 11) as g(n);
  end if;
  v_ov2 := (tests.pay_as(r, 'user', format('public.voucher_save_draft(%L, %L)', c, jsonb_build_object('type', 'expense', 'cash_account_id', r ->> 'box',
              'category_account_id', (select id from public.accounts where company_id = c and code = '5222'), 'amount', 700, 'voucher_date', v_d))) ->> 'id')::uuid;
  perform tests.pay_as(r, 'user', format('public.voucher_post(%L, %L)', c, v_ov2));
  v_args := tests.hcp_gl_args(r) || jsonb_build_object('to', greatest(v_d, ((r ->> 'cm')::date + interval '1 month' - interval '1 day')::date));
  v_own := tests.pay_as(r, 'user', format('public.report_general_ledger(%L, %L)', c, v_args));
  -- the owner's balance before the next day's line, and on it
  select (x ->> 'balance')::numeric into v_own_before from jsonb_array_elements(v_own -> 'rows') with ordinality t(x, i)
   where (x ->> 'entry_date')::date < v_d order by i desc limit 1;
  select (x ->> 'balance')::numeric into v_own_row from jsonb_array_elements(v_own -> 'rows') x
   where (x ->> 'entry_id')::uuid = (select journal_entry_id from public.vouchers where id = v_ov2);

  perform tests.as_user(tests.pay_k(r, 'mgr'));
  v_all := public.report_general_ledger(c, v_args);
  loop
    v := public.report_general_ledger(c, v_args || jsonb_build_object('limit', 1)
                                        || case when v_after is null then '{}'::jsonb else jsonb_build_object('after', v_after) end);
    v_pages := v_pages + 1;
    if v_prev is not null and (v_prev -> 'rows' -> 0) ? 'aggregated' then
      v_cross := v;   -- the page that starts after the aggregated cursor
    end if;
    v_prev := v;
    v_rows := v_rows || (v -> 'rows');
    v_after := v -> 'next';
    exit when v_after is null or jsonb_typeof(v_after) = 'null' or v_pages > 30;
  end loop;
  perform tests.as_postgres();
  return next is(jsonb_array_length(v_rows), jsonb_array_length(v_all -> 'rows'), 'hcp_07: one row per page, every row once');
  return next is(v_rows, v_all -> 'rows', 'hcp_07: the pages are the whole ledger, in order, with the same running balances');
  return next is((select count(*)::int from jsonb_array_elements(v_rows) x where x ? 'aggregated'), 1, 'hcp_07: the aggregated line is paged once');
  return next ok(v_cross is not null, 'hcp_07: a page starts after the aggregated cursor (a visible line follows it)');
  return next is((v_cross ->> 'opening_balance')::numeric, v_own_before, 'hcp_07: that page opens at the owner''s balance before the next day');
  return next is((v_cross -> 'rows' -> 0 ->> 'entry_id')::uuid, (select journal_entry_id from public.vouchers where id = v_ov2),
                 'hcp_07: that page''s line is the next day''s ordinary voucher');
  return next is((v_cross -> 'rows' -> 0 ->> 'balance')::numeric, v_own_row, 'hcp_07: and its running balance is the owner''s');
  return next is((v_prev ->> 'closing_balance')::numeric, (v_own ->> 'closing_balance')::numeric, 'hcp_07: the last page closes where the owner''s ledger does');
end $$;

-- ------------------------------------------------------------------ hcp_08 an employee party on a manual voucher
create or replace function tests.test_hcp_08_save_draft_employee_party()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hcp_new('hcp08@x.test');
  c uuid := tests.pay_k(r, 'company');
  v jsonb; v_id uuid;
  p jsonb;
begin
  p := jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'employee', 'party_id', r ->> 'e1', 'amount', 1000);
  -- the accountant holds hr.payroll.view: allowed (the draft is his)
  v := tests.pay_as(r, 'acc', format('public.voucher_save_draft(%L, %L)', c, p));
  v_id := (v ->> 'id')::uuid;
  return next is(v ->> 'status', 'draft', 'hcp_08: the accountant (hr.payroll.view) saves an employee-party draft');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'hr.payroll.view', false);
  v := tests.pay_ase(r, 'acc', format('public.voucher_save_draft(%L, %L)', c, p));
  return next is(v -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'party_type', 'code', 'not_allowed',
                                                                                'needs', jsonb_build_array('hr.payroll.view', 'hr.advances.manage'))),
                 'hcp_08: without hr.payroll.view / hr.advances.manage an employee party = party_type/not_allowed, naming the rights that may act');
  return next is(tests.pay_ase(r, 'acc', format('public.voucher_save_draft(%L, %L)', c, p || jsonb_build_object('id', v_id))) ->> 'code', 'NOT_FOUND',
                 'hcp_08: his earlier employee-party draft is hidden now = NOT_FOUND');
  return next is(tests.pay_ase(r, 'acc', format('public.voucher_post(%L, %L)', c, v_id)) ->> 'code', 'NOT_FOUND', 'hcp_08: and voucher_post = NOT_FOUND');
  perform tests.as_user(tests.pay_k(r, 'acc'));
  return next is((select count(*)::int from public.vouchers where id = v_id), 0, 'hcp_08: and the row is not listed');
  perform tests.as_postgres();
  -- an ordinary supplier-less payment with a counter account is unchanged for him
  v := tests.pay_as(r, 'acc', format('public.voucher_save_draft(%L, %L)', c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box',
         'counter_account_id', (select id from public.accounts where company_id = c and code = '5222'), 'amount', 1000)));
  return next is(v ->> 'status', 'draft', 'hcp_08: an ordinary payment draft is unchanged');
  -- the owner posts the employee-party draft (he sees it)
  v := tests.pay_as(r, 'user', format('public.voucher_post(%L, %L)', c, v_id));
  return next is(v ->> 'status', 'posted', 'hcp_08: the owner posts it');
end $$;

-- ------------------------------------------------------------------ hcp_09 hr.advances.manage alone
create or replace function tests.test_hcp_09_advances_manage_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hcp_new('hcp09@x.test');
  c uuid := tests.pay_k(r, 'company');
  v_hid uuid[] := tests.hcp_ids(r, 'hid');
begin
  -- the branch manager reads the box; give him hr.advances.manage (not hr.payroll.view)
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'hr.advances.manage', true);
  perform tests.as_user(tests.pay_k(r, 'mgr'));
  return next is((select string_agg(case when id = (r ->> 'pv')::uuid then 'pay' else 'adv' end, ',' order by 1) from public.vouchers where id = any (v_hid)),
                 'adv,adv', 'hcp_09: hr.advances.manage sees the two advance vouchers, not the pay voucher');
  return next is((select count(*)::int from public.journal_entries where id = any (v_hid)), 3, 'hcp_09: their entries and the reversal, not the pay entry');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ hcp_10 a USD box: the aggregated line's USD amount is the net
create or replace function tests.test_hcp_10_usd_box()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.hcp_new('hcp10@x.test');
  c uuid := tests.pay_k(r, 'company');
  v_box uuid; v_acc uuid; v_in uuid; v_out uuid; v_args jsonb; v_own jsonb; v jsonb; v_agg jsonb;
begin
  perform tests.as_user(tests.pay_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2600);
  v_box := (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', r ->> 'main', 'currency', 'USD', 'name', 'خزينة الدولار')) ->> 'id')::uuid;
  -- an employee pays 30 USD back, then is paid 100 USD (both employee vouchers: hidden from the branch manager)
  v_in := (public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'employee', 'party_id', r ->> 'e1',
             'amount', 30)) ->> 'id')::uuid;
  perform public.voucher_post(c, v_in);
  v_out := (public.voucher_save_draft(c, jsonb_build_object('type', 'payment', 'cash_account_id', v_box, 'party_type', 'employee', 'party_id', r ->> 'e1',
              'amount', 100)) ->> 'id')::uuid;
  perform public.voucher_post(c, v_out);
  perform tests.as_postgres();
  select account_id into v_acc from public.cash_accounts where id = v_box;
  v_args := jsonb_build_object('account_id', v_acc, 'branch_ids', jsonb_build_array(r ->> 'main'),
                               'from', r ->> 'cm', 'to', ((r ->> 'cm')::date + interval '1 month' - interval '1 day')::date);
  v_own := tests.pay_as(r, 'user', format('public.report_general_ledger(%L, %L)', c, v_args));
  v := tests.pay_as(r, 'mgr', format('public.report_general_ledger(%L, %L)', c, v_args));
  select x into v_agg from jsonb_array_elements(v -> 'rows') x where x ? 'aggregated';
  return next is(jsonb_array_length(v -> 'rows'), 1, 'hcp_10: the branch manager sees one aggregated line on the USD box');
  return next is((v_agg ->> 'amount_currency')::numeric || ':' || (v_agg ->> 'currency'), '-70.0000:USD',
                 'hcp_10: its USD amount is the net (+30 in, -100 out = -70), not the sum of both directions');
  return next is(array[(v_agg ->> 'debit')::numeric, (v_agg ->> 'credit')::numeric], array[30 * 2600, 100 * 2600]::numeric[],
                 'hcp_10: its SDG debit and credit are the gross sides');
  return next is((v_agg ->> 'balance_currency')::numeric, (v_own -> 'rows' -> 1 ->> 'balance_currency')::numeric,
                 'hcp_10: its USD running balance is the owner''s after both lines');
  return next is((v ->> 'closing_balance_currency')::numeric || ':' || (v ->> 'closing_balance')::numeric,
                 (v_own ->> 'closing_balance_currency')::numeric || ':' || (v_own ->> 'closing_balance')::numeric,
                 'hcp_10: the USD and SDG closing balances are the owner''s');
end $$;
