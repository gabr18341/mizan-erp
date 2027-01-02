-- T005 Task 13: a year of data for one large company, for supabase/perf/explain_checks.sql and scripts/perf-check.ts.
-- LOCAL ONLY. Run it on a database that holds the migrations and nothing else (the harness or `supabase start`), never on a remote project:
--   psql "$PERF_DB_URL" -X -q -v ON_ERROR_STOP=1 -f supabase/perf/seed_large.sql
-- (as `postgres`: it owns the tables; no superuser needed). The database is then for measuring only: the fixture writes straight into tables.
--
-- How it is built (the sizes are the brief's; psql variables can lower them, see below):
--   1. Masters through the RPCs, as the owner: the company (onboarding_create_company), branches B and C (branch_upsert, which adds their
--      warehouse and box), 10,000 items (item_upsert, one barcode and one list price each), 300 suppliers (every 10th in USD), 2,000 customers
--      (every 20th in USD), 50 employees over the 3 branches with a salary, members (branch manager and cashier of MAIN, hr, accountant, and an external accountant whose inventory.cost.view the owner
--      revoked: the cost-restricted reader, O5).
--   2. "Template" documents through the RPCs, day by day over the last 365 days, so each is exactly what the application writes (entries, stock
--      moves and costs, payments, allocations, audit rows): opening purchases (invoices of 150 lines, every item in every branch, day -364), :pur_tpl purchase invoices
--      of 20 lines, :sales_tpl sales invoices of 1-17 lines (two in three for the cash customer, paid cash; the rest on credit to a named
--      customer), :rcpt customer receipts and :spay supplier payments with the automatic allocation, :exp expense vouchers, attendance for
--      every working day, 10 employee advances (dated today: advance_create takes no date) and 12 monthly payroll runs (create, approve, pay from each branch's box).
--   3. Volume by cloning: every template sales invoice gets :sales_clones copies and every template purchase invoice :pur_clones copies, with all
--      their rows (invoice, lines, stock moves and their costs, journal entries and lines, payments). A clone k of a row: every uuid that is
--      not a master (company, branch, warehouse, item, unit, account, box, tax, price list, member, user) becomes md5(uuid || ':' || k), so
--      the clone's rows point at each other exactly as the template's do; a customer / supplier moves to another of the same currency;
--      the dates move to another day of the year (the day's age a -> (a + 37k) mod 365); numbers get '-k'. The rows are inserted with the
--      tables' user triggers off (the guards and audit triggers; the deferred balance checks would only re-prove the template's balance) and
--      the template's audit rows are copied for the first :audit_k clones (copying them all would need ~6 GB; the report measures audit size
--      per 1000 documents on the template documents, which went through the RPCs).
--   3a. The sales to the cash customer become till sales in shifts (T011).
--   3b. A small SECOND company through the RPCs (2,000 sales invoices, 102 purchase invoices, ~90 receipts): scripts/perf-check.ts flags a
--      read of a big table that is not bound to the caller's company (fix round 1, I3).
--   3c. Sales for later delivery through the RPCs (T012): 1,000 of 1-4 lines over the last 60 days, a third untouched, a third half
--      delivered, a third delivered whole, and one invoice of 60 lines (perf.k later_invoice) for the form and the note.
--   3e. Purchases received later through the RPCs (T013): 500 of 20 lines over the last 60 days, a third untouched, a third received in half, a third whole; one of 200
--      lines and one of 20 untouched (perf.k later_purchase, later_purchase_20) for the form and the note.
--   3f. Three purchases received in half (T013 PR 3): one of 200 lines and one of 20 for the claim, and one of 200 lines with a claim that stands, for its cancel (perf.k claim_purchase,
--      claim_purchase_20, standing_claim).
--   3g. Import expenses (T013 PR 4a): 1,000 over the last 60 days, and two purchases of 200 lines received in half, one untouched and one with a distribution of five expenses that
--      stands, for its cancel (perf.k import_purchase, standing_distribution; the five free expenses are perf.import_expense).
--      And 300 suppliers' bills for such expenses, unpaid, one of them named by a payment (T013 PR 4b; perf.k import_account, bill_supplier, bill_line).
--   3h. An import in dollars of 200 lines received in half, with an expense distributed over it, for a claim with its freight (T013 PR 5a; perf.k claim_import).
--   3d. The log's moments (T014-5): the template documents are written in a few long transactions, so thousands of them share one now(). In production every
--      call is a transaction of its own; here every 12 rows become one, 25 seconds apart, going back from the day's moment.
--   4. VACUUM ANALYZE.
-- Defaults (the brief): 1,000 + 99,000 sales invoices = 100,000; 500 + 4,500 purchase invoices = 5,000; ~1,000,000 stock moves.
-- The fixture's identities (company, users) are kept in perf.k for explain_checks.sql. No real e-mail address: the users are <role>@perf.invalid.

\if :{?sales_tpl} \else \set sales_tpl 1000 \endif
\if :{?sales_clones} \else \set sales_clones 99 \endif
\if :{?pur_tpl} \else \set pur_tpl 500 \endif
\if :{?pur_clones} \else \set pur_clones 9 \endif
\if :{?audit_k} \else \set audit_k 15 \endif
\if :{?rcpt} \else \set rcpt 600 \endif
\if :{?spay} \else \set spay 600 \endif
\if :{?exp} \else \set exp 300 \endif
\if :{?n_items} \else \set n_items 10000 \endif
\set ON_ERROR_STOP 1
\timing off

\o /dev/null
select set_config('perf.sales_tpl', :'sales_tpl', false), set_config('perf.pur_tpl', :'pur_tpl', false), set_config('perf.rcpt', :'rcpt', false),
       set_config('perf.spay', :'spay', false), set_config('perf.exp', :'exp', false), set_config('perf.n_items', :'n_items', false),
       set_config('perf.sales_clones', :'sales_clones', false), set_config('perf.pur_clones', :'pur_clones', false),
       set_config('perf.audit_k', :'audit_k', false);
\o

-- refuse anything but an empty local database: the seed writes straight into tables (fix round 1, I4)
do $$
begin
  if exists (select 1 from public.companies) or to_regclass('perf.k') is not null then
    raise exception 'seed_large: not an empty local database (it holds companies or an earlier seed); run it only right after the migrations';
  end if;
end $$;

create schema perf;
create table perf.k (k text primary key, v uuid not null);
create or replace function perf.k(p text) returns uuid language sql stable as $$ select v from perf.k where k = p $$;
create or replace function perf.as_(p text) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', perf.k(p)::text, 'role', 'authenticated')::text, false) $$;
create table perf.log (step text, took interval, at timestamptz default clock_timestamp());

-- ======================================================================= 1. masters
do $$
declare u uuid; x text; r jsonb; c uuid; v uuid; fy uuid; y int; p uuid; pl uuid; t0 timestamptz := clock_timestamp(); n int := current_setting('perf.n_items')::int;
begin
  foreach x in array array['owner', 'mgr', 'cs', 'hr', 'acc', 'ext'] loop
    u := gen_random_uuid();
    insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
    values (u, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', x || '@perf.invalid', now(), now());
    insert into public.profiles (user_id, full_name) values (u, x) on conflict (user_id) do nothing;
    insert into perf.k values (x, u);
  end loop;
  perform perf.as_('owner');
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة الأداء', 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid;
  insert into perf.k values ('company', c), ('main', (r ->> 'branch_id')::uuid);
  insert into perf.k values ('b', (public.branch_upsert(c, '{"code":"B","name_ar":"فرع ب"}') ->> 'id')::uuid);
  insert into perf.k values ('c3', (public.branch_upsert(c, '{"code":"C","name_ar":"فرع ج"}') ->> 'id')::uuid);
  perform set_config('request.jwt.claims', '', false);
  -- a paying company (not a trial that ends in 14 days), so writes stay allowed whatever the day
  update public.companies set status = 'active', subscription_ends_at = now() + interval '400 days' where id = c;
  foreach x in array array['mgr:branch_manager:MAIN', 'cs:cashier:MAIN', 'hr:hr:', 'acc:accountant:', 'ext:external_accountant:'] loop
    insert into public.company_members (company_id, user_id, role, all_branches, status)
    values (c, perf.k(split_part(x, ':', 1)), split_part(x, ':', 2), split_part(x, ':', 3) = '', 'active') returning id into v;
    if split_part(x, ':', 3) <> '' then
      insert into public.member_branches (company_id, member_id, branch_id)
      select c, v, b.id from public.branches b where b.company_id = c and b.code = split_part(x, ':', 3);
    end if;
  end loop;
  -- the fiscal years the last 400 days need
  select extract(year from min(start_date))::int into y from public.fiscal_years where company_id = c;
  while make_date(y, 1, 1) > current_date - 400 loop
    y := y - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (c, make_date(y, 1, 1), make_date(y, 12, 31)) returning id into fy;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select c, fy, (make_date(y, 1, 1) + make_interval(months => g))::date, ((make_date(y, 1, 1) + make_interval(months => g + 1))::date - 1)
      from generate_series(0, 11) g;
  end loop;
  -- a USD rate for every week of the last 400 days (back-dated documents take the rate of their date)
  insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
  select c, 'USD', 2400 + (400 - g), now() - make_interval(days => g), perf.k('owner') from generate_series(400, 1, -7) g;
  perform perf.as_('owner');
  -- O5: the owner takes the cost view away from the external accountant (the cost-restricted reader of the books)
  perform public.role_override_set(c, 'external_accountant', 'inventory.cost.view', false);
  perform public.exchange_rate_set(c, 'USD', 2650);
  select id into p from public.units where company_id = c and name_ar = 'حبة';
  select id into pl from public.price_lists where company_id = c order by is_default desc, created_at limit 1;
  insert into perf.k values ('piece', p);
  for i in 1 .. n loop
    perform public.item_upsert(c, jsonb_build_object('code', 'I' || lpad(i::text, 5, '0'), 'name_ar', 'صنف ' || i, 'kind', 'stock', 'base_unit_id', p,
       'price_currency', 'SDG', 'track_batches', false, 'is_weighed', false,
       'prices', jsonb_build_array(jsonb_build_object('price_list_id', pl, 'unit_id', p, 'price', 100 + i % 900)),
       'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', jsonb_build_array('62' || lpad(i::text, 11, '0'))))));
  end loop;
  insert into perf.log (step, took) values ('items', clock_timestamp() - t0); t0 := clock_timestamp();
  for i in 1 .. 300 loop
    perform public.supplier_upsert(c, jsonb_build_object('name', 'مورد ' || i, 'currency', case when i % 10 = 0 then 'USD' else 'SDG' end,
      'payment_terms_days', 30, 'phone', '0900' || lpad(i::text, 6, '0')));
  end loop;
  for i in 1 .. 2000 loop
    perform public.customer_upsert(c, jsonb_build_object('name', 'عميل ' || i, 'currency', case when i % 20 = 0 then 'USD' else 'SDG' end,
      'credit_limit', 1000000000, 'payment_terms_days', 30));
  end loop;
  insert into perf.k select 'usdbox', (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', perf.k('main'), 'currency', 'USD',
                                                                                      'name', 'خزينة الدولار')) ->> 'id')::uuid;
  perform perf.as_('hr');
  for i in 1 .. 50 loop
    v := (public.employee_upsert(c, jsonb_build_object('full_name', 'موظف ' || i, 'hired_on', current_date - 800,
          'branch_id', case when i <= 20 then perf.k('main') when i <= 35 then perf.k('b') else perf.k('c3') end)) ->> 'id')::uuid;
    perform public.employee_salary_set(c, v, jsonb_build_object('effective_from', current_date - 800, 'basic', 300000 + i * 10000, 'currency', 'SDG'));
  end loop;
  insert into perf.log (step, took) values ('parties and employees', clock_timestamp() - t0);
end $$;

-- lookup tables of the fixture (the template loop and the cloner read them)
create table perf.item as select row_number() over (order by i.code) as n, i.id, ip.price
  from public.items i join public.item_prices ip on ip.company_id = i.company_id and ip.item_id = i.id where i.company_id = perf.k('company');
create unique index on perf.item (n);
create table perf.wh as select b.code, b.id as branch_id, w.id as warehouse_id,
       (select x.id from public.cash_accounts x where x.company_id = b.company_id and x.branch_id = b.id and x.kind = 'cash' and x.currency = 'SDG'
         order by x.created_at limit 1) as box
  from public.branches b join public.warehouses w on w.company_id = b.company_id and w.branch_id = b.id and w.is_default_sales
 where b.company_id = perf.k('company');

-- ======================================================================= 2. template documents, day by day
do $$
declare
  c uuid := perf.k('company'); t0 timestamptz := clock_timestamp(); r jsonb; ln jsonb; w record; d date; cu uuid; tot numeric; nsale int := 0; npur int := 0;
  n_items int := current_setting('perf.n_items')::int;
  n_sales int := current_setting('perf.sales_tpl')::int; n_pur int := current_setting('perf.pur_tpl')::int;
  n_rcpt int := current_setting('perf.rcpt')::int; n_spay int := current_setting('perf.spay')::int; n_exp int := current_setting('perf.exp')::int;
  v_cash uuid; v_exp uuid[]; s uuid; k int; q int; v_emp uuid[];
begin
  perform perf.as_('owner');
  select id into v_cash from public.customers where company_id = c and is_cash_customer;
  select array_agg(id order by code) into v_exp from public.accounts where company_id = c and code in ('5221', '5222', '5223', '5224', '5225', '5229');
  select array_agg(id order by code) into v_emp from public.employees where company_id = c;
  -- opening stock: invoices of 150 lines (an invoice takes 200 at most) a branch at day -364 (every item in every branch, 1000 each)
  for w in select * from perf.wh order by code loop
    for g in 0 .. (n_items - 1) / 150 loop
      select jsonb_agg(jsonb_build_object('item_id', i.id, 'qty', 1000, 'unit_cost', 40 + i.n % 20) order by i.n) into ln
        from perf.item i where (i.n - 1) / 150 = g;
      r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w.warehouse_id, 'supplier_id',
             (select id from public.suppliers where company_id = c and currency = 'SDG' order by code offset g % 270 limit 1),
             'invoice_date', current_date - 364, 'supplier_invoice_no', 'OPEN-' || w.code || '-' || g, 'lines', ln));
      perform public.purchase_invoice_post(c, (r ->> 'id')::uuid, gen_random_uuid());
    end loop;
  end loop;
  insert into perf.log (step, took) values ('opening purchases', clock_timestamp() - t0); t0 := clock_timestamp();
  for a in reverse 363 .. 0 loop
    d := current_date - a;
    -- purchases of the day (template purchase invoices: 20 lines, one in ten from a USD supplier)
    while npur < n_pur * (364 - a) / 364 loop
      npur := npur + 1;
      select * into w from perf.wh order by code offset npur % 3 limit 1;
      select id into s from public.suppliers where company_id = c and currency = case when npur % 10 = 0 then 'USD' else 'SDG' end
        order by code offset (npur * 7) % (case when npur % 10 = 0 then 30 else 270 end) limit 1;
      select jsonb_agg(jsonb_build_object('item_id', i.id, 'qty', 50, 'unit_cost', case when npur % 10 = 0 then 0.02 else 45 end) order by i.n) into ln
        from perf.item i where i.n in (select 1 + (npur * 131 + g * 487) % n_items from generate_series(1, 20) g);
      r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w.warehouse_id, 'supplier_id', s, 'invoice_date', d,
             'supplier_invoice_no', 'SUP-' || npur, 'lines', ln));
      perform public.purchase_invoice_post(c, (r ->> 'id')::uuid, gen_random_uuid());
    end loop;
    -- sales of the day: 1 to 15 lines; two in three for the cash customer, paid cash; the rest on credit to a named SDG customer
    while nsale < n_sales * (364 - a) / 364 loop
      nsale := nsale + 1;
      select * into w from perf.wh order by code offset nsale % 3 limit 1;
      q := 1 + (nsale * 7) % 17;
      select jsonb_agg(jsonb_build_object('item_id', i.id, 'qty', 1 + i.n % 2, 'unit_price', i.price) order by i.n),
             round(sum((1 + i.n % 2) * i.price), 2) into ln, tot
        from perf.item i where i.n in (select distinct 1 + (nsale * 389 + g * 1009) % n_items from generate_series(1, q) g);
      if nsale % 3 = 0 then
        select id into cu from public.customers where company_id = c and not is_cash_customer and currency = 'SDG'
          order by code offset (nsale * 13) % 1900 limit 1;
        r := public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', w.warehouse_id, 'customer_id', cu, 'invoice_date', d, 'lines', ln,
               'payments', jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', tot, 'currency', 'SDG'))));
      else
        r := public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', w.warehouse_id, 'customer_id', v_cash, 'invoice_date', d, 'lines', ln,
               'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', tot, 'currency', 'SDG'))));
      end if;
      perform public.sales_invoice_post(c, (r ->> 'id')::uuid, null);
    end loop;
    -- customer receipts and supplier payments of the day (no allocation list: the automatic plan, oldest first)
    for g in 1 .. (n_rcpt * (365 - a) / 365 - n_rcpt * (364 - a) / 365) loop
      select id into cu from public.customers where company_id = c and not is_cash_customer and currency = 'SDG'
        order by code offset ((a * 31 + g) * 13) % 1900 limit 1;
      perform public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', cu, 'amount', 500 + (a * 17) % 3000,
        'currency', 'SDG', 'cash_account_id', (select box from perf.wh where code = 'MAIN'), 'receipt_date', d));
    end loop;
    for g in 1 .. (n_spay * (365 - a) / 365 - n_spay * (364 - a) / 365) loop
      select id into s from public.suppliers where company_id = c and currency = 'SDG' order by code offset ((a * 29 + g) * 7) % 270 limit 1;
      perform public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'amount', 20000 + (a * 37) % 30000, 'confirm_surplus', 50000,   -- T014-3: some pay above the debt
        'currency', 'SDG', 'cash_account_id', (select box from perf.wh where code = 'MAIN'), 'payment_date', d));
    end loop;
    for g in 1 .. (n_exp * (365 - a) / 365 - n_exp * (364 - a) / 365) loop
      select * into w from perf.wh order by code offset (a + g) % 3 limit 1;
      perform public.voucher_post(c, (public.voucher_save_draft(c, jsonb_build_object('type', 'expense', 'cash_account_id', w.box,
        'category_account_id', v_exp[1 + (a + g) % 6], 'amount', 1000 + (a * 53) % 9000, 'voucher_date', d::text, 'note', 'مصروف')) ->> 'id')::uuid);
    end loop;
  end loop;
  insert into perf.log (step, took) values ('template documents', clock_timestamp() - t0); t0 := clock_timestamp();

  -- HR: attendance (present every working day, a few absences and late days), 10 advances, 12 monthly runs (create, approve, pay)
  perform perf.as_('hr');
  for a in reverse 370 .. 1 loop
    d := current_date - a;
    continue when extract(isodow from d) = 5;   -- Friday
    perform public.attendance_record(c, (select jsonb_agg(jsonb_build_object('employee_id', e, 'day', d,
             'status', case when (a + o) % 41 = 0 then 'absent' else 'present' end,
             'late_minutes', case when (a + o) % 17 = 0 then 15 else 0 end))
        from unnest(v_emp) with ordinality as x(e, o)));
  end loop;
  for g in 1 .. 10 loop
    perform public.advance_create(c, jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', v_emp[g * 5], 'amount', 60000, 'installments', 6,
      'start_month', to_char(current_date, 'YYYY-MM'),
      'cash_account_id', (select w2.box from perf.wh w2 join public.employees e on e.branch_id = w2.branch_id where e.id = v_emp[g * 5])));
  end loop;
  insert into perf.log (step, took) values ('attendance and advances', clock_timestamp() - t0); t0 := clock_timestamp();
  for m in reverse 12 .. 1 loop
    perform perf.as_('hr');
    r := public.payroll_run_create(c, (date_trunc('month', current_date) - make_interval(months => m))::date, null);
    perform perf.as_('acc');
    perform public.payroll_run_approve(c, (r ->> 'id')::uuid);
    for w in select * from perf.wh order by code loop
      perform public.payroll_run_pay(c, (r ->> 'id')::uuid, w.box,
        (select array_agg(e.id) from public.employees e where e.company_id = c and e.branch_id = w.branch_id));
    end loop;
  end loop;
  insert into perf.log (step, took) values ('payroll runs', clock_timestamp() - t0);
  perform set_config('request.jwt.claims', '', false);
end $$;

-- ======================================================================= 3. clones
-- masters: ids a clone keeps; parties: the customer / supplier groups a clone moves within (same currency, the cash customer stays)
create table perf.master (id uuid primary key, kind text, idx int);
insert into perf.master (id, kind)
select id, 'm' from public.branches where company_id = perf.k('company') union
select id, 'm' from public.warehouses where company_id = perf.k('company') union
select id, 'm' from public.items where company_id = perf.k('company') union
select id, 'm' from public.item_units where company_id = perf.k('company') union
select id, 'm' from public.units where company_id = perf.k('company') union
select id, 'm' from public.accounts where company_id = perf.k('company') union
select id, 'm' from public.cash_accounts where company_id = perf.k('company') union
select id, 'm' from public.taxes where company_id = perf.k('company') union
select id, 'm' from public.price_lists where company_id = perf.k('company') union
select id, 'm' from public.company_members where company_id = perf.k('company') union
select id, 'm' from public.employees where company_id = perf.k('company') union
select id, 'm' from public.stock_balances where company_id = perf.k('company') union
select id, 'm' from auth.users union
select perf.k('company'), 'm' on conflict do nothing;
insert into perf.master (id, kind, idx)
select id, case when is_cash_customer then 'm' else 'cust_' || lower(currency) end,
       (row_number() over (partition by is_cash_customer, currency order by code) - 1)::int from public.customers where company_id = perf.k('company');
insert into perf.master (id, kind, idx)
select id, 'sup_' || lower(currency), (row_number() over (partition by currency order by code) - 1)::int from public.suppliers where company_id = perf.k('company');
create table perf.party as select kind, array_agg(id order by idx) as ids from perf.master where idx is not null group by kind;
create unique index on perf.party (kind);

-- the template documents (their age in days) and every row that belongs to one of them
create table perf.tdoc as
select 'sales' as kind, id as doc_id, current_date - invoice_date as age from public.sales_invoices where company_id = perf.k('company') and status = 'posted'
union all
select 'purchase', id, current_date - invoice_date from public.purchase_invoices
 where company_id = perf.k('company') and status = 'posted' and supplier_invoice_no like 'SUP-%';
create unique index on perf.tdoc (doc_id);
create table perf.trow (tbl text, row_id uuid, doc_id uuid);
insert into perf.trow
select 'sales_invoices', d.doc_id, d.doc_id from perf.tdoc d where d.kind = 'sales' union all
select 'purchase_invoices', d.doc_id, d.doc_id from perf.tdoc d where d.kind = 'purchase' union all
select 'sales_invoice_lines', l.id, l.invoice_id from public.sales_invoice_lines l join perf.tdoc d on d.doc_id = l.invoice_id union all
select 'purchase_invoice_lines', l.id, l.invoice_id from public.purchase_invoice_lines l join perf.tdoc d on d.doc_id = l.invoice_id union all
select 'stock_moves', m.id, m.source_id from public.stock_moves m join perf.tdoc d on d.doc_id = m.source_id union all
select 'stock_move_costs', m.id, m.source_id from public.stock_moves m join perf.tdoc d on d.doc_id = m.source_id union all
select 'journal_entries', e.id, e.source_id from public.journal_entries e join perf.tdoc d on d.doc_id = e.source_id union all
select 'journal_lines', l.id, e.source_id from public.journal_lines l join public.journal_entries e on e.id = l.entry_id join perf.tdoc d on d.doc_id = e.source_id
union all
select 'document_payments', p.id, p.document_id from public.document_payments p join perf.tdoc d on d.doc_id = p.document_id;
create index on perf.trow (tbl, row_id);
analyze perf.master; analyze perf.tdoc; analyze perf.trow;

-- a row of a clone: the jsonb of the template row with its uuids, dates, numbers and parties moved (see the header)
create or replace function perf.remap(j jsonb, k int, delta int) returns jsonb language sql stable as $$
  select jsonb_object_agg(e.key,
    case
      when e.value = 'null'::jsonb then e.value
      when e.key in ('invoice_date', 'due_date', 'entry_date', 'voucher_date') then to_jsonb((e.value #>> '{}')::date + delta)
      when e.key in ('move_date', 'posted_at', 'created_at', 'updated_at', 'occurred_at', 'client_created_at')
        then to_jsonb((e.value #>> '{}')::timestamptz + make_interval(days => delta))
      when e.key in ('number', 'supplier_invoice_no') then to_jsonb((e.value #>> '{}') || '-' || k)
      when m.kind like 'cust_%' or m.kind like 'sup_%' then to_jsonb(p.ids[1 + (m.idx + k * 7) % cardinality(p.ids)])
      when m.kind is not null then e.value
      when jsonb_typeof(e.value) = 'string' and (e.value #>> '{}') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        then to_jsonb(md5((e.value #>> '{}') || ':' || k)::uuid)
      else e.value
    end)
  from jsonb_each(j) e
  left join perf.master m on m.id = case when jsonb_typeof(e.value) = 'string'
                                          and (e.value #>> '{}') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                         then (e.value #>> '{}')::uuid end
  left join perf.party p on p.kind = m.kind
$$;

-- clones the template rows of one table (p_key: the column that holds the row id of perf.trow) for k in 1 .. the kind's clone count
create or replace function perf.clone(p_tbl text, p_key text, p_kind text, p_n int) returns bigint language plpgsql as $$
declare v_cols text; v_from text; v_n bigint;   -- a generated column is in neither list (x.* gave it a value: purchase_invoices.known_due_date)
begin
  select string_agg(quote_ident(a.attname), ', ' order by a.attnum), string_agg('x.' || quote_ident(a.attname), ', ' order by a.attnum) into v_cols, v_from
    from pg_attribute a where a.attrelid = ('public.' || p_tbl)::regclass and a.attnum > 0 and not a.attisdropped and a.attidentity = '' and a.attgenerated = '';
  execute format($q$
    insert into public.%1$I (%2$s)
    select %7$s from public.%1$I t
      join perf.trow r on r.tbl = %3$L and r.row_id = t.%4$I
      join perf.tdoc d on d.doc_id = r.doc_id and d.kind = %5$L
      cross join generate_series(1, %6$s) g(k)
      cross join lateral jsonb_populate_record(null::public.%1$I, perf.remap(to_jsonb(t), g.k, d.age - (d.age + 37 * g.k) %% 365)) x$q$,
    p_tbl, v_cols, p_tbl, p_key, p_kind, p_n, v_from);
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- the big tables are cloned with explicit column lists (perf.remap costs ~0.5 ms a row): u = the clone's uuid, pt = the clone's party
create or replace function perf.u(p uuid, k int) returns uuid language sql immutable as $$ select md5(p::text || ':' || k)::uuid $$;
create or replace function perf.pt(p uuid, k int) returns uuid language sql stable as $$
  select coalesce((select x.ids[1 + (m.idx + k * 7) % cardinality(x.ids)] from perf.master m join perf.party x on x.kind = m.kind where m.id = p), p) $$;
create or replace view perf.tk as   -- (template row, clone k, day shift)
  select r.tbl, r.row_id, g.k, d.age - (d.age + 37 * g.k) % 365 as delta
    from perf.trow r join perf.tdoc d on d.doc_id = r.doc_id
    cross join lateral generate_series(1, case d.kind when 'sales' then current_setting('perf.sales_clones')::int
                                                   else current_setting('perf.pur_clones')::int end) g(k);

do $$
declare t text; t0 timestamptz; n bigint;
begin
  foreach t in array array['sales_invoices', 'purchase_invoices', 'sales_invoice_lines', 'purchase_invoice_lines', 'journal_entries', 'journal_lines',
                           'stock_moves', 'stock_move_costs', 'document_payments'] loop
    execute format('alter table public.%I disable trigger user', t);
  end loop;
  -- the entries first: the documents and the move costs refer to them
  foreach t in array array['journal_entries:id', 'sales_invoices:id', 'document_payments:id', 'purchase_invoices:id'] loop
    t0 := clock_timestamp();
    n := perf.clone(split_part(t, ':', 1), split_part(t, ':', 2), 'sales', current_setting('perf.sales_clones')::int)
       + perf.clone(split_part(t, ':', 1), split_part(t, ':', 2), 'purchase', current_setting('perf.pur_clones')::int);
    insert into perf.log (step, took) values ('clone ' || split_part(t, ':', 1) || ' (' || n || ' rows)', clock_timestamp() - t0);
  end loop;

  t0 := clock_timestamp();
  insert into public.journal_lines (id, company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit, currency, amount_currency,
                                    exchange_rate, party_type, party_id, memo, counterparty_branch_id, created_at)
  select perf.u(l.id, x.k), l.company_id, perf.u(l.entry_id, x.k), l.line_no, l.account_id, l.branch_id, l.entry_date + x.delta, l.debit, l.credit,
         l.currency, l.amount_currency, l.exchange_rate, l.party_type, perf.pt(l.party_id, x.k), l.memo, l.counterparty_branch_id,
         l.created_at + make_interval(days => x.delta)
    from perf.tk x join public.journal_lines l on l.id = x.row_id where x.tbl = 'journal_lines';
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('clone journal_lines (' || n || ' rows)', clock_timestamp() - t0); t0 := clock_timestamp();

  insert into public.sales_invoice_lines (id, company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price, gross,
                                          discount, header_discount, tax_id, tax_rate, tax_inclusive, net, tax_amount, line_total, batch_id, weight_from_barcode)
  select perf.u(l.id, x.k), l.company_id, perf.u(l.invoice_id, x.k), l.line_no, l.item_id, l.item_unit_id, l.qty, l.factor, l.base_qty, l.unit_price,
         l.list_price, l.gross, l.discount, l.header_discount, l.tax_id, l.tax_rate, l.tax_inclusive, l.net, l.tax_amount, l.line_total, l.batch_id,
         l.weight_from_barcode
    from perf.tk x join public.sales_invoice_lines l on l.id = x.row_id where x.tbl = 'sales_invoice_lines';
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('clone sales_invoice_lines (' || n || ' rows)', clock_timestamp() - t0); t0 := clock_timestamp();

  insert into public.purchase_invoice_lines (id, company_id, invoice_id, line_no, item_id, unit_id, qty, factor, base_qty, unit_cost, discount, tax_id,
                                             tax_rate, tax_inclusive, gross, discount_amount, net, tax_amount, line_total, batch_no, expiry_date, batch_id,
                                             order_line_id, allocated_extra_cost_base, unit_cost_base, note)
  select perf.u(l.id, x.k), l.company_id, perf.u(l.invoice_id, x.k), l.line_no, l.item_id, l.unit_id, l.qty, l.factor, l.base_qty, l.unit_cost,
         l.discount, l.tax_id, l.tax_rate, l.tax_inclusive, l.gross, l.discount_amount, l.net, l.tax_amount, l.line_total, l.batch_no, l.expiry_date,
         l.batch_id, l.order_line_id, l.allocated_extra_cost_base, l.unit_cost_base, l.note
    from perf.tk x join public.purchase_invoice_lines l on l.id = x.row_id where x.tbl = 'purchase_invoice_lines';
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('clone purchase_invoice_lines (' || n || ' rows)', clock_timestamp() - t0); t0 := clock_timestamp();

  insert into public.stock_moves (id, company_id, branch_id, warehouse_id, item_id, batch_id, move_date, qty, move_type, source_type, source_id,
                                  source_line_id, created_at, created_by)
  select perf.u(m.id, x.k), m.company_id, m.branch_id, m.warehouse_id, m.item_id, m.batch_id, m.move_date + make_interval(days => x.delta), m.qty,
         m.move_type, m.source_type, perf.u(m.source_id, x.k), perf.u(m.source_line_id, x.k), m.created_at + make_interval(days => x.delta), m.created_by
    from perf.tk x join public.stock_moves m on m.id = x.row_id where x.tbl = 'stock_moves';
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('clone stock_moves (' || n || ' rows)', clock_timestamp() - t0); t0 := clock_timestamp();

  insert into public.stock_move_costs (move_id, company_id, unit_cost_base, cost_amount, cost_diff_amount, rounding_amount, avg_cost_before,
                                       last_cost_before, journal_entry_id, neg_qty, covered_qty, reverses_move_id)
  select perf.u(c.move_id, x.k), c.company_id, c.unit_cost_base, c.cost_amount, c.cost_diff_amount, c.rounding_amount, c.avg_cost_before,
         c.last_cost_before, perf.u(c.journal_entry_id, x.k), c.neg_qty, c.covered_qty, perf.u(c.reverses_move_id, x.k)
    from perf.tk x join public.stock_move_costs c on c.move_id = x.row_id where x.tbl = 'stock_move_costs';
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('clone stock_move_costs (' || n || ' rows)', clock_timestamp() - t0);

  foreach t in array array['sales_invoices', 'purchase_invoices', 'sales_invoice_lines', 'purchase_invoice_lines', 'journal_entries', 'journal_lines',
                           'stock_moves', 'stock_move_costs', 'document_payments'] loop
    execute format('alter table public.%I enable trigger user', t);
  end loop;
end $$;

-- the template documents' audit rows, for the first :audit_k clones (record ids and dates moved like the rows; the jsonb images kept)
do $$
declare t0 timestamptz := clock_timestamp(); n bigint;
begin
  insert into audit.log (company_id, occurred_at, user_id, member_id, branch_id, terminal_id, action, table_name, record_id, document_number,
                         old_data, new_data, approved_by, context)
  select l.company_id, l.occurred_at + make_interval(days => x.delta), l.user_id, l.member_id, l.branch_id, l.terminal_id, l.action, l.table_name,
         perf.u(l.record_id, x.k), l.document_number, l.old_data, l.new_data, l.approved_by, l.context
    from audit.log l
    join perf.tk x on x.tbl = l.table_name and x.row_id = l.record_id and x.k <= current_setting('perf.audit_k')::int
   where l.company_id = perf.k('company');
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('clone audit.log (' || n || ' rows)', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3a. the till (T011)
-- The sales to the cash customer become till sales, so the reads that group a shift are measured: branches MAIN and B close a shift every day; branch C
-- leaves one open for a month at a time (the largest shifts a careless shop makes). Straight into the tables, as the clones.
do $$
declare c uuid := perf.k('company'); v_m uuid; t0 timestamptz := clock_timestamp(); n bigint;
begin
  select id into v_m from public.company_members where company_id = c and user_id = perf.k('cs');
  insert into public.pos_terminals (id, company_id, branch_id, code, name, status, approved_at)
  select perf.u(b.id, -1), c, b.id, b.code || '9', 'جهاز ' || b.code, 'active', now() - interval '400 days' from public.branches b where b.company_id = c;
  create temp table till as
    select i.id, i.branch_id, case when b.code = 'C' then date_trunc('month', i.invoice_date)::date else i.invoice_date end as day
      from public.sales_invoices i join public.branches b on b.id = i.branch_id join public.customers u on u.id = i.customer_id and u.is_cash_customer
     where i.company_id = c and i.status = 'posted';
  insert into public.pos_shifts (id, company_id, branch_id, terminal_id, cash_account_id, cashier_member_id, status, opened_at, opening_cash, closed_at, counted_cash, expected_cash)
  select md5(t.branch_id::text || t.day)::uuid, c, t.branch_id, perf.u(t.branch_id, -1),
         (select x.id from public.cash_accounts x where x.company_id = c and x.branch_id = t.branch_id and x.kind = 'cash' and x.currency = 'SDG' order by x.created_at limit 1),
         v_m, 'closed', t.day, 0, t.day + 1, 0, 0
    from till t group by t.branch_id, t.day;
  alter table public.sales_invoices disable trigger user;
  update public.sales_invoices i set origin = 'pos', terminal_id = perf.u(t.branch_id, -1), shift_id = md5(t.branch_id::text || t.day)::uuid, cashier_member_id = v_m, client_created_at = i.posted_at
    from till t where t.id = i.id;
  get diagnostics n = row_count;
  alter table public.sales_invoices enable trigger user;
  drop table pg_temp.till;
  insert into perf.log (step, took) values ('till sales (' || n || ' rows)', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3b. a small second company (fix round 1, I3)
-- So that a read across companies is visible to scripts/perf-check.ts: a scan of a big table must name company_id and read no more rows
-- than the caller's company holds. Through the RPCs: 200 items, 50 customers, 5 suppliers, opening stock, 100 purchase invoices,
-- 2,000 sales invoices (one in three on credit) and 100 customer receipts over the same year.
do $$
declare
  u uuid := gen_random_uuid(); r jsonb; c uuid; p uuid; pl uuid; w uuid; box uuid; v_cash uuid; ln jsonb; tot numeric; d date; cu uuid;
  t0 timestamptz := clock_timestamp(); n_sales int := 0; n_pur int := 0;
begin
  insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
  values (u, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'owner2@perf.invalid', now(), now());
  insert into public.profiles (user_id, full_name) values (u, 'owner2') on conflict (user_id) do nothing;
  insert into perf.k values ('owner2', u);
  perform perf.as_('owner2');
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'الشركة الثانية', 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid;
  insert into perf.k values ('company2', c);
  perform set_config('request.jwt.claims', '', false);
  update public.companies set status = 'active', subscription_ends_at = now() + interval '400 days' where id = c;
  insert into public.fiscal_years (company_id, start_date, end_date)
  select c, f.start_date, f.end_date from public.fiscal_years f where f.company_id = perf.k('company')
     and not exists (select 1 from public.fiscal_years x where x.company_id = c and x.start_date = f.start_date);
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
  select c, y.id, fp.start_date, fp.end_date
    from public.fiscal_periods fp join public.fiscal_years f on f.id = fp.fiscal_year_id
    join public.fiscal_years y on y.company_id = c and y.start_date = f.start_date
   where fp.company_id = perf.k('company') and not exists (select 1 from public.fiscal_periods x where x.company_id = c and x.start_date = fp.start_date);
  perform perf.as_('owner2');
  select id into p from public.units where company_id = c and name_ar = 'حبة';
  select id into pl from public.price_lists where company_id = c order by is_default desc, created_at limit 1;
  select id into w from public.warehouses where company_id = c and kind = 'normal' and is_default_sales limit 1;
  select id into box from public.cash_accounts where company_id = c and kind = 'cash' and currency = 'SDG' order by created_at limit 1;
  select id into v_cash from public.customers where company_id = c and is_cash_customer;
  for i in 1 .. 200 loop
    perform public.item_upsert(c, jsonb_build_object('code', 'J' || lpad(i::text, 5, '0'), 'name_ar', 'صنف ' || i, 'kind', 'stock', 'base_unit_id', p,
       'price_currency', 'SDG', 'track_batches', false, 'is_weighed', false,
       'prices', jsonb_build_array(jsonb_build_object('price_list_id', pl, 'unit_id', p, 'price', 200 + i)),
       'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', jsonb_build_array('64' || lpad(i::text, 11, '0'))))));
  end loop;
  for i in 1 .. 5 loop
    perform public.supplier_upsert(c, jsonb_build_object('name', 'مورد ' || i, 'currency', 'SDG', 'payment_terms_days', 30));
  end loop;
  for i in 1 .. 50 loop
    perform public.customer_upsert(c, jsonb_build_object('name', 'عميل ' || i, 'currency', 'SDG', 'credit_limit', 1000000000, 'payment_terms_days', 30));
  end loop;
  create temp table c2item as select row_number() over (order by i.code) as n, i.id, ip.price
    from public.items i join public.item_prices ip on ip.company_id = i.company_id and ip.item_id = i.id where i.company_id = c;
  for g in 0 .. 1 loop
    select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 100000, 'unit_cost', 50) order by x.n) into ln from c2item x where (x.n - 1) / 100 = g;
    r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'invoice_date', current_date - 364, 'supplier_invoice_no', 'C2-OPEN-' || g,
           'supplier_id', (select id from public.suppliers where company_id = c order by code limit 1), 'lines', ln));
    perform public.purchase_invoice_post(c, (r ->> 'id')::uuid, gen_random_uuid());
  end loop;
  for a in reverse 363 .. 0 loop
    d := current_date - a;
    while n_pur < 100 * (364 - a) / 364 loop
      n_pur := n_pur + 1;
      select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 20, 'unit_cost', 55) order by x.n) into ln
        from c2item x where x.n in (select 1 + (n_pur * 17 + k * 19) % 200 from generate_series(1, 10) k);
      r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'invoice_date', d, 'supplier_invoice_no', 'C2-' || n_pur,
             'supplier_id', (select id from public.suppliers where company_id = c order by code offset n_pur % 5 limit 1), 'lines', ln));
      perform public.purchase_invoice_post(c, (r ->> 'id')::uuid, gen_random_uuid());
    end loop;
    while n_sales < 2000 * (364 - a) / 364 loop
      n_sales := n_sales + 1;
      select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 1, 'unit_price', x.price) order by x.n), round(sum(x.price), 2) into ln, tot
        from c2item x where x.n in (select distinct 1 + (n_sales * 7 + k * 13) % 200 from generate_series(1, 1 + n_sales % 5) k);
      if n_sales % 3 = 0 then
        select id into cu from public.customers where company_id = c and not is_cash_customer order by code offset n_sales % 50 limit 1;
        r := public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'customer_id', cu, 'invoice_date', d, 'lines', ln,
               'payments', jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', tot, 'currency', 'SDG'))));
      else
        r := public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'customer_id', v_cash, 'invoice_date', d, 'lines', ln,
               'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', tot, 'currency', 'SDG'))));
      end if;
      perform public.sales_invoice_post(c, (r ->> 'id')::uuid, null);
    end loop;
    if a % 4 = 0 then
      select id into cu from public.customers where company_id = c and not is_cash_customer order by code offset a % 50 limit 1;
      perform public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', cu, 'amount', 300,
        'currency', 'SDG', 'cash_account_id', box, 'receipt_date', d));
    end if;
  end loop;
  drop table pg_temp.c2item;
  perform set_config('request.jwt.claims', '', false);
  insert into perf.log (step, took) values ('second company', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3c. sales for later delivery (T012)
do $$
declare
  c uuid := perf.k('company'); t0 timestamptz := clock_timestamp(); w uuid; ln jsonb; tot numeric; r jsonb; v uuid; cu uuid; cus uuid[]; d date; k int;
begin
  perform perf.as_('owner');
  select warehouse_id into w from perf.wh where branch_id = perf.k('main');
  select array_agg(x.id order by x.code) into cus from (select id, code from public.customers where company_id = c and not is_cash_customer and currency = 'SDG' order by code limit 200) x;
  update public.customers set credit_limit = 1000000000000 where id = any (cus);
  for i in 0 .. 1000 loop
    d := (now() at time zone 'Africa/Khartoum')::date - (60 - i * 60 / 1000);     -- the company's day, whatever the server's
    k := case when i = 0 then 60 else 1 + i % 4 end;
    cu := cus[1 + i % 200];
    select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 2, 'unit_price', x.price) order by x.n), round(sum(2 * x.price), 2) into ln, tot
      from perf.item x where x.n in (select 1 + (i * 37 + j * 101) % (select count(*) from perf.item) from generate_series(1, k) j);
    r := public.sales_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'customer_id', cu, 'invoice_date', d, 'delivery_mode', 'later', 'lines', ln,
           'payments', jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', tot, 'currency', 'SDG'))));
    v := (r ->> 'id')::uuid;
    perform public.sales_invoice_post(c, v, null);
    if i = 0 then
      insert into perf.k values ('later_invoice', v), ('main_wh', w);
    elsif i % 3 > 0 then
      perform public.delivery_note_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'warehouse_id', w, 'note_date', d, 'lines', (
        select jsonb_agg(jsonb_build_object('invoice_line_id', s.line_id, 'qty', i % 3)) from public.sales_line_reservations s where s.company_id = c and s.invoice_id = v)));
    end if;
  end loop;
  perform set_config('request.jwt.claims', '', false);
  insert into perf.log (step, took) values ('later deliveries', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3e. purchases received later (T013)
do $$
declare
  c uuid := perf.k('company'); t0 timestamptz := clock_timestamp(); w uuid := perf.k('main_wh'); ln jsonb; r jsonb; v uuid; s uuid; sup uuid[]; d date; k int;
begin
  perform perf.as_('owner');
  select array_agg(x.id order by x.code) into sup from (select id, code from public.suppliers where company_id = c and currency = 'SDG' order by code limit 50) x;
  for i in 0 .. 501 loop
    d := (now() at time zone 'Africa/Khartoum')::date - (60 - i * 60 / 501);
    k := case when i = 0 then 200 else 20 end;
    s := sup[1 + i % 50];
    select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 10, 'unit_cost', round(x.price * 0.7, 2)) order by x.n) into ln
      from perf.item x where x.n in (select 1 + (i * 53 + j * 7) % (select count(*) from perf.item) from generate_series(1, k) j);
    r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'supplier_id', s, 'invoice_date', d, 'supplier_invoice_no', 'LATER-' || i, 'receipt_mode', 'later', 'lines', ln));
    v := (r ->> 'id')::uuid;
    perform public.purchase_invoice_post(c, v, gen_random_uuid());
    if i <= 1 then
      insert into perf.k values (case i when 0 then 'later_purchase' else 'later_purchase_20' end, v);
    elsif i % 3 > 0 then
      perform public.receipt_note_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'warehouse_id', w, 'note_date', d, 'lines', (
        select jsonb_agg(jsonb_build_object('invoice_line_id', x.line_id, 'qty', 5 * (i % 3))) from public.purchase_line_receipts x where x.company_id = c and x.invoice_id = v)));
    end if;
  end loop;
  perform set_config('request.jwt.claims', '', false);
  insert into perf.log (step, took) values ('later purchases', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3f. claims on suppliers (T013 PR 3)
do $$
declare
  c uuid := perf.k('company'); t0 timestamptz := clock_timestamp(); w uuid := perf.k('main_wh'); ln jsonb; r jsonb; v uuid; s uuid; d date := (now() at time zone 'Africa/Khartoum')::date - 5; k int;
begin
  perform perf.as_('owner');
  select x.id into s from public.suppliers x where x.company_id = c and x.currency = 'SDG' order by x.code limit 1;
  for i in 1 .. 3 loop
    k := case when i = 3 then 20 else 200 end;
    select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 10, 'unit_cost', round(x.price * 0.7, 2)) order by x.n) into ln
      from perf.item x where x.n in (select 1 + (i * 31 + j * 11) % (select count(*) from perf.item) from generate_series(1, k) j);
    r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'supplier_id', s, 'invoice_date', d, 'supplier_invoice_no', 'CLAIM-' || i, 'receipt_mode', 'later', 'lines', ln));
    v := (r ->> 'id')::uuid;
    perform public.purchase_invoice_post(c, v, gen_random_uuid());
    perform public.receipt_note_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'warehouse_id', w, 'note_date', d, 'lines', (
      select jsonb_agg(jsonb_build_object('invoice_line_id', x.line_id, 'qty', 5)) from public.purchase_line_receipts x where x.company_id = c and x.invoice_id = v)));
    if i = 2 then
      r := public.purchase_claim_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'lines', (
        select jsonb_agg(jsonb_build_object('invoice_line_id', x.line_id, 'qty', 2, 'reason', 'missing')) from public.purchase_line_receipts x where x.company_id = c and x.invoice_id = v)));
      insert into perf.k values ('standing_claim', (r ->> 'id')::uuid);
    else insert into perf.k values (case i when 1 then 'claim_purchase' else 'claim_purchase_20' end, v); end if;
  end loop;
  perform set_config('request.jwt.claims', '', false);
  insert into perf.log (step, took) values ('claims', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3g. expenses distributed over a shipment (T013 PR 4a)
create table perf.import_expense (n int primary key, line_id uuid not null);
grant select on perf.import_expense to authenticated;
do $$
declare
  c uuid := perf.k('company'); t0 timestamptz := clock_timestamp(); w uuid := perf.k('main_wh'); b uuid; ln jsonb; r jsonb; v uuid; s uuid; e uuid; today date := (now() at time zone 'Africa/Khartoum')::date; d date := today - 5;
begin
  select x.branch_id into b from public.warehouses x where x.id = w;
  select x.id into s from public.suppliers x where x.company_id = c and x.currency = 'SDG' order by x.code limit 1;
  for i in 1 .. 1010 loop
    e := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id) values (e, c, b, case when i <= 10 then d else today - i % 60 end, 'draft', 'manual', e);
    perform private.post_journal(c, b, case when i <= 10 then d else today - i % 60 end, 'manual', e, 'مصروف استيراد', jsonb_build_array(
      jsonb_build_object('account_id', (select a.id from public.accounts a where a.company_id = c and a.code = '512' || i % 10), 'debit', 1000 + i), jsonb_build_object('account_key', 'opening_balance', 'credit', 1000 + i)));
    if i <= 10 then insert into perf.import_expense select i, l.id from public.journal_lines l where l.company_id = c and l.entry_id = e and l.debit > 0; end if;
  end loop;
  perform perf.as_('owner');
  for i in 1 .. 2 loop
    select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 10, 'unit_cost', round(x.price * 0.7, 2)) order by x.n) into ln
      from perf.item x where x.n in (select 1 + (i * 37 + j * 11) % (select count(*) from perf.item) from generate_series(1, 200) j);
    r := public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'supplier_id', s, 'invoice_date', d, 'supplier_invoice_no', 'IMPORT-' || i, 'receipt_mode', 'later', 'lines', ln));
    v := (r ->> 'id')::uuid;
    perform public.purchase_invoice_post(c, v, gen_random_uuid());
    perform public.receipt_note_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'warehouse_id', w, 'note_date', d, 'lines', (
      select jsonb_agg(jsonb_build_object('invoice_line_id', x.line_id, 'qty', 5)) from public.purchase_line_receipts x where x.company_id = c and x.invoice_id = v)));
    if i = 1 then insert into perf.k values ('import_purchase', v);
    else
      r := public.expense_distribution_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'sources', (select jsonb_agg(jsonb_build_object('journal_line_id', x.line_id, 'basis', 'value') order by x.n) from perf.import_expense x where x.n > 5)));
      insert into perf.k values ('standing_distribution', (r ->> 'id')::uuid);
    end if;
  end loop;
  insert into perf.k select 'import_account', a.id from public.accounts a where a.company_id = c and a.code = '5123';
  insert into perf.k values ('bill_supplier', s), ('main_branch', b);
  for i in 1 .. 300 loop
    r := public.import_expense_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'account_id', perf.k('import_account'), 'currency', 'SDG', 'amount', 1000 + i, 'tax_amount', 170, 'expense_date', today - i % 30,
      'payee', jsonb_build_object('type', 'supplier', 'supplier_id', s, 'branch_id', b)));
  end loop;
  insert into perf.k select 'bill_line', l.id from public.journal_lines l where l.company_id = c and l.entry_id = (r ->> 'entry_id')::uuid and l.party_type = 'supplier';
  perform set_config('request.jwt.claims', '', false);
  insert into perf.log (step, took) values ('import expenses', clock_timestamp() - t0);
end $$;

-- ======================================================================= 3h. an import whose lost goods are claimed with their freight (T013 PR 5a)
do $$
declare
  c uuid := perf.k('company'); t0 timestamptz := clock_timestamp(); w uuid := perf.k('main_wh'); ln jsonb; r jsonb; v uuid; s uuid; d date := (now() at time zone 'Africa/Khartoum')::date - 5;
begin
  perform perf.as_('owner');
  select x.id into s from public.suppliers x where x.company_id = c and x.currency = 'USD' order by x.code limit 1;
  select jsonb_agg(jsonb_build_object('item_id', x.id, 'qty', 10, 'unit_cost', round(x.price * 0.0003 + 1, 2)) order by x.n) into ln
    from perf.item x where x.n in (select 1 + (43 + j * 13) % (select count(*) from perf.item) from generate_series(1, 200) j);
  v := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', w, 'supplier_id', s, 'invoice_date', d, 'supplier_invoice_no', 'CIF-1', 'exchange_rate', 2500, 'receipt_mode', 'later', 'lines', ln)) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v, gen_random_uuid());
  perform public.purchase_import_set(c, v, '{"is_import": true, "incoterm": "CIF"}');
  perform public.receipt_note_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'warehouse_id', w, 'note_date', d, 'lines', (
    select jsonb_agg(jsonb_build_object('invoice_line_id', x.line_id, 'qty', 5)) from public.purchase_line_receipts x where x.company_id = c and x.invoice_id = v)));
  r := public.import_expense_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'account_id', perf.k('import_account'), 'currency', 'SDG', 'amount', 500000,
    'payee', jsonb_build_object('type', 'supplier', 'supplier_id', perf.k('bill_supplier'), 'branch_id', perf.k('main_branch'))));
  perform public.expense_distribution_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v, 'sources', jsonb_build_array(jsonb_build_object('basis', 'quantity', 'journal_line_id',
    (select l.id from public.journal_lines l where l.company_id = c and l.entry_id = (r ->> 'entry_id')::uuid and l.account_id = perf.k('import_account'))))));
  insert into perf.k values ('claim_import', v);
  perform set_config('request.jwt.claims', '', false);
  insert into perf.log (step, took) values ('a claim with its freight', clock_timestamp() - t0);
end $$;

-- ======================================================================= 4. statistics
do $$ declare n bigint; t0 timestamptz := clock_timestamp(); begin
  update audit.log l set occurred_at = l.occurred_at - x.k * interval '25 seconds'
    from (select id, (row_number() over (partition by company_id, occurred_at order by id desc) - 1) / 12 as k from audit.log) x
   where x.id = l.id and x.k > 0;
  get diagnostics n = row_count;
  insert into perf.log (step, took) values ('spread the moments of audit.log (' || n || ' rows)', clock_timestamp() - t0);
end $$;

select format('vacuum analyze %I.%I', schemaname, tablename) from pg_tables where schemaname in ('public', 'audit', 'perf') \gexec
select step, took from perf.log order by at;

-- what explain_checks.sql measures against: the MAIN SDG box (and its account), the busiest credit customer / SDG supplier / item
insert into perf.k
select 'box', x.id from public.cash_accounts x where x.company_id = perf.k('company') and x.branch_id = perf.k('main') and x.kind = 'cash'
   and x.currency = 'SDG' order by x.created_at limit 1;
insert into perf.k select 'box_account', x.account_id from public.cash_accounts x where x.id = perf.k('box');
insert into perf.k
select 'busy_customer', i.customer_id from public.sales_invoices i join public.customers c on c.id = i.customer_id and not c.is_cash_customer
 where i.company_id = perf.k('company') group by i.customer_id order by count(*) desc, i.customer_id limit 1;
insert into perf.k
select 'busy_supplier', i.supplier_id from public.purchase_invoices i join public.suppliers s on s.id = i.supplier_id and s.currency = 'SDG'
 where i.company_id = perf.k('company') group by i.supplier_id order by count(*) desc, i.supplier_id limit 1;
insert into perf.k
select 'busy_item', m.item_id from public.stock_moves m where m.company_id = perf.k('company') group by m.item_id order by count(*) desc, m.item_id limit 1;
-- the checks run as `authenticated` and read perf.k
grant usage on schema perf to authenticated;
grant select on perf.k to authenticated;
grant execute on function perf.k(text) to authenticated;
