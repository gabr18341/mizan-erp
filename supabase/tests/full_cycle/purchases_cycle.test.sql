-- T007b Task 16: the purchases cycle end to end, against written figures (it replaces the owner's manual trial, tasks/T007-manual-trial.md
-- parts 1, 2 and 6). Tests only: every figure below is what the RPCs produce, and each one carries the line that derives it from the inputs
-- and names the function that computes it. Where the owner's trial expected something else, the comment says so (marked «owner:»).
--
-- The fixed inputs (the brief). D1 = today - 3, D2 = today - 2, D3 = today - 1 in the company's time zone (never a fixed date; the fiscal
-- years they need are created by tests.fcp_cover). One company through onboarding (owner `user`, branch MAIN, its warehouse `w`, its SDG box
-- on 1111), a USD box `ubox` (1113), a USD supplier `s` with 30 days terms, item A (no minimum) and item B (minimum 10, nothing in stock).
--   1. USD rate 2,600 from D1. Invoice on D1: A 10 x 10 USD on credit + freight 26,000 SDG paid in cash from the SDG box.
--   2. Return on D2 of 2 units of A against that invoice.
--   3. USD rate 2,700 from D3. Payment on D3 of the remaining 80 USD from the USD box: 75 USD paid + 5 USD earned discount.
--   4. B is short (minimum 10, balance 0): purchase_order_from_shortages; then an order of 20, received on two invoices (12, then 8) paid in
--      cash from the USD box at today's rate (2,700) so the supplier's balance stays at zero.
--   fcp_07 runs the owner's own inputs (rate 2,500, 100 x 2 USD, freight 50,000, return 10, payment 170 + 10 discount, minimum 200, an order of
--   120 received as 70 + 50) to set his figures next to the code's.
--
--   fcp_01 the invoice: A's unit cost 28,600, the entry, the supplier owed 100 USD, the due date
--   fcp_02 the return: 20 USD back to the supplier at the invoice's rate, A leaves at its average cost, the difference on 5111
--   fcp_03 the payment with an earned discount: Cr 4214, the currency difference on 5511, the supplier at zero in USD and in SDG
--   fcp_04 the supplier's statement and the AP aging after the payment: nothing owed
--   fcp_05 shortages to an order of 20, received 12 + 8 => received; B on hand 20
--   fcp_06 the whole cycle: the trial balance balances, the stock ledger ties, the supplier and the aging at zero, the purchases summary
--   fcp_07 the owner's manual trial (parts 1, 2, 6.2, 6.4, 6.6) with his inputs
-- Helpers are local (fcp_*; not test_-prefixed) and use only _helpers.sql, so the bundle of this folder stays small.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.fcp_k(r jsonb, k text)
returns uuid language sql immutable as $$ select (r ->> k)::uuid $$;

-- the fiscal years back to p_date (a test company has only the current year; D1 falls in the previous one from 1 to 3 January)
create or replace function tests.fcp_cover(p_company uuid, p_date date)
returns void language plpgsql as $$
declare v_min date; v_y int; v_id uuid;
begin
  perform tests.as_postgres();
  select min(f.start_date) into v_min from public.fiscal_years f where f.company_id = p_company;
  while v_min > p_date loop
    v_y := extract(year from v_min)::int - 1;
    insert into public.fiscal_years (company_id, start_date, end_date) values (p_company, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) returning id into v_id;
    insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
    select p_company, v_id, (make_date(v_y, 1, 1) + make_interval(months => m.n))::date, ((make_date(v_y, 1, 1) + make_interval(months => m.n + 1))::date - 1)
      from generate_series(0, 11) as m(n);
    v_min := make_date(v_y, 1, 1);
  end loop;
end $$;

-- a stock item of the piece unit, through item_upsert (as the caller)
create or replace function tests.fcp_item(p_company uuid, p_code text, p_unit uuid, p_extra jsonb default '{}'::jsonb)
returns uuid language sql as $$
  select (public.item_upsert(p_company, jsonb_build_object('code', p_code, 'name_ar', 'صنف ' || p_code, 'kind', 'stock', 'base_unit_id', p_unit,
            'price_currency', 'SDG', 'track_batches', false, 'is_weighed', false,
            'units', jsonb_build_array(jsonb_build_object('unit_id', p_unit, 'factor', 1, 'barcodes', '[]'::jsonb)))
          || coalesce(p_extra, '{}'::jsonb)) ->> 'id')::uuid $$;

-- the fixture: a company through onboarding, the USD box, the USD supplier, items A and B, the rates (p_rate1 from D1, p_rate3 from D3) and the
-- dates. p_days: how far back D1 is (3 = D1, D2, D3 on three past days; 0 = everything today, the owner's own trial). Claims are cleared.
create or replace function tests.fcp_new(p_email text, p_rate1 numeric default 2600, p_rate3 numeric default 2700, p_days int default 3,
                                         p_min_b numeric default 10)
returns jsonb language plpgsql as $$
declare
  u uuid := tests.create_user(p_email); r jsonb; c uuid; m uuid; v_tz text; v_today date; d1 date; d2 date; d3 date; v_piece uuid;
  v_ubox uuid; v_s uuid; v_a uuid; v_b uuid;
begin
  perform tests.set_claims(u);
  r := public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي'));
  c := (r ->> 'company_id')::uuid; m := (r ->> 'branch_id')::uuid;
  perform tests.as_postgres();
  select timezone into v_tz from public.companies where id = c;
  v_today := (now() at time zone v_tz)::date;
  d1 := v_today - p_days; d2 := v_today - greatest(p_days - 1, 0); d3 := v_today - greatest(p_days - 2, 0);
  perform tests.fcp_cover(c, d1);
  select id into v_piece from public.units where company_id = c and name_ar = 'حبة';
  -- the rates in force from the start of D1 and of D3 (exchange_rate_set always writes "now"; a past rate is a row with its time)
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', p_rate1, d1::timestamp at time zone v_tz);
  if d3 > d1 then
    insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', p_rate3, d3::timestamp at time zone v_tz);
  end if;
  perform tests.as_user(u);
  v_ubox := (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', m, 'currency', 'USD', 'name', 'صندوق الدولار')) ->> 'id')::uuid;
  v_s := (public.supplier_upsert(c, '{"name":"مورد الدورة","currency":"USD","payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_a := tests.fcp_item(c, 'A', v_piece);
  v_b := tests.fcp_item(c, 'B', v_piece, jsonb_build_object('min_stock', p_min_b));
  perform tests.as_postgres();
  return jsonb_build_object('user', u, 'company', c, 'main', m, 'tz', v_tz, 'today', v_today, 'd1', d1, 'd2', d2, 'd3', d3,
    'w', (select id from public.warehouses where company_id = c and kind = 'normal'),
    'box', (select id from public.cash_accounts where company_id = c and branch_id = m and currency = 'SDG'),
    'ubox', v_ubox, 's', v_s, 'a', v_a, 'b', v_b, 'piece', v_piece);
end $$;

-- the cycle up to a step: 1 the invoice, 2 + the return, 3 + the payment. Adds inv / ret / pay (the RPCs' answers) to r.
create or replace function tests.fcp_cycle(r jsonb, p_upto int)
returns jsonb language plpgsql as $$
declare c uuid := tests.fcp_k(r, 'company'); v_d uuid; v_inv jsonb; v_ret jsonb; v_pay jsonb;
begin
  perform tests.as_user(tests.fcp_k(r, 'user'));
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'invoice_date', r ->> 'd1',
           'supplier_invoice_no', 'T-1', 'lines', jsonb_build_array(jsonb_build_object('item_id', r ->> 'a', 'qty', 10, 'unit_cost', 10)),
           'extra_costs', jsonb_build_array(jsonb_build_object('description', 'نقل', 'amount', 26000, 'paid_by', 'cash', 'cash_account_id', r ->> 'box')))) ->> 'id')::uuid;
  v_inv := public.purchase_invoice_post(c, v_d, gen_random_uuid());
  r := r || jsonb_build_object('inv', v_inv);
  if p_upto >= 2 then
    v_ret := public.purchase_return_post(c, jsonb_build_object('invoice_id', v_inv ->> 'id', 'return_date', r ->> 'd2',
               'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_inv -> 'lines' -> 0 ->> 'line_id', 'qty', 2))), gen_random_uuid());
    r := r || jsonb_build_object('ret', v_ret);
  end if;
  if p_upto >= 3 then
    v_pay := public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', r ->> 's',
               'cash_account_id', r ->> 'ubox', 'amount', 75, 'discount_earned', 5, 'payment_date', r ->> 'd3'));
    r := r || jsonb_build_object('pay', v_pay);
  end if;
  perform tests.as_postgres();
  return r;
end $$;

-- the lines of an entry: code:debit:credit[:USD amount] in line order
create or replace function tests.fcp_entry(p_entry uuid)
returns text language sql stable as $$
  select coalesce(string_agg(a.code || ':' || l.debit::numeric(20,2) || ':' || l.credit::numeric(20,2)
                             || case when l.currency <> 'SDG' then ':' || l.currency || ' ' || l.amount_currency::numeric(20,2) else '' end, ',' order by l.line_no), '')
    from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.entry_id = p_entry $$;

-- what we owe the supplier: in his currency (USD lines) and in SDG (every line), credit - debit, posted entries
create or replace function tests.fcp_owed(p_company uuid, p_sup uuid, p_currency text)
returns numeric language sql stable as $$
  select coalesce(sum(case when p_currency = 'USD' then case when l.currency = 'USD' then sign(l.credit - l.debit) * l.amount_currency else 0 end
                           else l.credit - l.debit end), 0)
    from public.journal_lines l join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
   where l.company_id = p_company and l.party_type = 'supplier' and l.party_id = p_sup and e.status = 'posted' $$;

-- an account's balance by code (debit - credit), and its USD amount (debit-positive)
create or replace function tests.fcp_bal(p_company uuid, p_code text)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.code = p_code $$;

create or replace function tests.fcp_usd(p_company uuid, p_code text)
returns numeric language sql stable as $$
  select coalesce(sum(sign(l.debit - l.credit) * l.amount_currency) filter (where l.currency = 'USD'), 0)
    from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company and a.code = p_code $$;

-- an item's quantity on hand (all warehouses) and average cost (item_costs)
create or replace function tests.fcp_qty(p_item uuid)
returns numeric language sql stable as $$ select coalesce(sum(qty), 0) from public.stock_balances where item_id = p_item $$;

create or replace function tests.fcp_avg(p_item uuid)
returns numeric language sql stable as $$ select round(avg_cost_base, 2) from public.item_costs where item_id = p_item $$;

-- the invariants after each scenario: stock balance = sum(moves); the stock ledger (1141) = the stock value; every entry balances; the
-- supplier control (2111) = its supplier lines
create or replace function tests.fcp_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = p_company group by 1, 2, 3
                    except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = p_company) x), 0,
                 p_label || 'stock balance = sum(moves)');
  return next is(tests.fcp_bal(p_company, '1141'), (select coalesce(sum(stock_value_base), 0) from public.item_costs where company_id = p_company),
                 p_label || 'the inventory account 1141 = the stock value of item_costs');
  return next is((select count(*)::int from public.journal_entries e where e.company_id = p_company
                     and (select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.company_id = p_company and l.entry_id = e.id) <> 0), 0,
                 p_label || 'every entry balances');
  return next is(tests.fcp_bal(p_company, '2111'),
                 (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l where l.company_id = p_company and l.party_type = 'supplier'),
                 p_label || 'the suppliers account 2111 = its supplier lines');
end $$;

-- ------------------------------------------------------------------ fcp_01 the invoice (purchase_invoice_post)
create or replace function tests.test_fcp_01_invoice_landed_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_cycle(tests.fcp_new('fcp01@example.test'), 1); c uuid := tests.fcp_k(r, 'company'); o jsonb := r -> 'inv';
begin
  -- the rate is the invoice date's (private.current_rate at D1): 2,600
  return next is((o ->> 'exchange_rate')::numeric, 2600::numeric, 'fcp_01: the invoice takes the rate of D1, 2,600');
  -- purchase_invoice_post: unit_cost_base = unit cost x rate + the line's share of the SDG extra costs / qty = 10 x 2,600 + 26,000 / 10 = 28,600
  -- (the reference is purchases_invoices pin_04; the SDG freight is not multiplied by the rate). owner 1.5 uses the same rule: 5,500.
  return next is((o -> 'lines' -> 0 ->> 'unit_cost_base')::numeric, 28600::numeric, 'fcp_01: A''s unit cost = 10 x 2,600 + 26,000 / 10 = 28,600');
  -- the single line takes the whole freight (extra costs are spread on line value; one line = 100%)
  return next is((o -> 'lines' -> 0 ->> 'allocated_extra_cost_base')::numeric, 26000::numeric, 'fcp_01: the one line carries all of the 26,000 freight');
  -- total = 10 x 10 = 100 USD; total_base = 100 x 2,600 = 260,000; balance_due = the credit part = 100 USD (the freight is paid in cash)
  return next is(((o ->> 'total')::numeric, (o ->> 'total_base')::numeric, (o ->> 'balance_due')::numeric, (o ->> 'extra_costs_total')::numeric),
                 (100::numeric, 260000::numeric, 100::numeric, 26000::numeric), 'fcp_01: 100 USD = 260,000 SDG owed to the supplier; freight 26,000');
  -- due date = invoice date + the supplier's 30 days (migration 20270121000002); owner 1.2 says the same
  return next is((o ->> 'due_date')::date, (r ->> 'd1')::date + 30, 'fcp_01: due 30 days after the invoice date');
  -- the entry: Dr 1141 = 10 x 28,600 = 286,000; Cr 2111 100 USD (x 2,600 = 260,000) named for the supplier; Cr 1111 (the SDG box) 26,000
  return next is(tests.fcp_entry((o ->> 'entry_id')::uuid), '1141:286000.00:0.00,2111:0.00:260000.00:USD 100.00,1111:0.00:26000.00',
                 'fcp_01: Dr inventory 286,000 / Cr suppliers 100 USD (260,000) / Cr the SDG box 26,000');
  return next is((select entry_date from public.journal_entries where id = (o ->> 'entry_id')::uuid), (r ->> 'd1')::date, 'fcp_01: the entry is dated D1');
  -- the stock: 10 on hand at an average of 28,600 (item_costs, private.apply_stock_move)
  return next is((tests.fcp_qty(tests.fcp_k(r, 'a')), tests.fcp_avg(tests.fcp_k(r, 'a'))), (10::numeric, 28600::numeric), 'fcp_01: A 10 on hand at 28,600');
  return next is(tests.fcp_owed(c, tests.fcp_k(r, 's'), 'USD'), 100::numeric, 'fcp_01: we owe the supplier 100 USD');
  return query select * from tests.fcp_ties(c, 'fcp_01: ');
end $$;

-- ------------------------------------------------------------------ fcp_02 the return (purchase_return_post)
create or replace function tests.test_fcp_02_return()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_cycle(tests.fcp_new('fcp02@example.test'), 2); c uuid := tests.fcp_k(r, 'company'); x jsonb := r -> 'ret';
begin
  -- a return against an invoice takes the invoice's rate (decision D), not D2's: 2,600; total 2 x 10 = 20 USD = 52,000 SDG
  return next is(((x ->> 'exchange_rate')::numeric, (x ->> 'total')::numeric, (x ->> 'total_base')::numeric), (2600::numeric, 20::numeric, 52000::numeric),
                 'fcp_02: 2 x 10 = 20 USD back at the invoice''s 2,600 = 52,000');
  -- the goods leave at the CURRENT average (decision E): 2 x 28,600 = 57,200
  return next is((x ->> 'inventory_amount')::numeric, 57200::numeric, 'fcp_02: A leaves at its average: 2 x 28,600 = 57,200');
  -- 5111 takes the difference: 52,000 - 57,200 = -5,200, a debit (the freight of the returned units stays a cost: 2 x 2,600)
  return next is((x ->> 'cogs_amount')::numeric, -5200::numeric, 'fcp_02: the 5,200 of freight on the returned units goes to 5111');
  return next is(tests.fcp_entry((x ->> 'entry_id')::uuid), '2111:52000.00:0.00:USD 20.00,1141:0.00:57200.00,5111:5200.00:0.00',
                 'fcp_02: Dr suppliers 20 USD (52,000) / Cr inventory 57,200 / Dr 5111 5,200');
  -- 10 - 2 = 8 on hand; the average does not move (2 out at the average)
  return next is((tests.fcp_qty(tests.fcp_k(r, 'a')), tests.fcp_avg(tests.fcp_k(r, 'a'))), (8::numeric, 28600::numeric), 'fcp_02: A 8 on hand, still 28,600');
  -- 100 - 20 = 80 USD; in SDG 260,000 - 52,000 = 208,000
  return next is((tests.fcp_owed(c, tests.fcp_k(r, 's'), 'USD'), tests.fcp_owed(c, tests.fcp_k(r, 's'), 'SDG')), (80::numeric, 208000::numeric),
                 'fcp_02: we owe 80 USD (208,000 SDG)');
  return query select * from tests.fcp_ties(c, 'fcp_02: ');
end $$;

-- ------------------------------------------------------------------ fcp_03 the payment with an earned discount (supplier_payment_post)
create or replace function tests.test_fcp_03_payment_discount_fx()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_cycle(tests.fcp_new('fcp03@example.test'), 3); c uuid := tests.fcp_k(r, 'company'); p jsonb := r -> 'pay';
begin
  -- the payment's rate is D3's (private.sales_rate_at(payment_date)): 2,700; 75 paid + 5 discount settle the 80 USD left on the invoice
  return next is(((p ->> 'exchange_rate')::numeric, (p -> 'allocations' -> 0 ->> 'amount')::numeric, (p ->> 'unallocated')::numeric),
                 (2700::numeric, 80::numeric, 0::numeric), 'fcp_03: 75 + 5 = 80 USD allocated to the invoice at 2,700, nothing on account');
  -- the currency difference is on the whole 80 USD settled: 80 x (2,700 - 2,600) = 8,000, a loss (we pay more SDG per dollar)
  return next is(((p -> 'allocations' -> 0 ->> 'rate_doc')::numeric, (p -> 'allocations' -> 0 ->> 'rate_pay')::numeric, (p ->> 'fx_diff_base')::numeric),
                 (2600::numeric, 2700::numeric, 8000::numeric), 'fcp_03: 80 x (2,700 - 2,600) = 8,000 of currency difference');
  -- private.voucher_post_core: Dr 2111 80 USD x 2,700 = 216,000 / Dr 5511 (fx_loss) 8,000 / Cr 1113 (the USD box) 75 USD x 2,700 = 202,500
  -- / Cr 4214 (discount earned) 5 USD x 2,700 = 13,500 (the discount is valued at the PAYMENT's rate, and the 5 USD carry their share of the
  -- 8,000: 5 x 100 = 500) / Cr 2111 8,000 in SDG (back to the booked value of the 80 USD: 80 x 2,600 = 208,000)
  return next is(tests.fcp_entry((p ->> 'journal_entry_id')::uuid),
                 '2111:216000.00:0.00:USD 80.00,5511:8000.00:0.00,1113:0.00:202500.00:USD 75.00,4214:0.00:13500.00:USD 5.00,2111:0.00:8000.00',
                 'fcp_03: Dr 2111 80 USD (216,000), Dr 5511 8,000 / Cr the USD box 75 USD (202,500), Cr 4214 5 USD (13,500), Cr 2111 8,000');
  return next is((p ->> 'payment_date')::date, (r ->> 'd3')::date, 'fcp_03: dated D3');
  -- the supplier: 100 - 20 - 80 = 0 USD; in SDG 260,000 - 52,000 - 216,000 + 8,000 = 0
  return next is((tests.fcp_owed(c, tests.fcp_k(r, 's'), 'USD'), tests.fcp_owed(c, tests.fcp_k(r, 's'), 'SDG')), (0::numeric, 0::numeric),
                 'fcp_03: the supplier is at 0 in USD and in SDG');
  return next is((select private.document_allocated(c, 'purchase_invoice', (r -> 'inv' ->> 'id')::uuid)), 80::numeric,
                 'fcp_03: the invoice carries 80 USD of allocations (100 - the 20 of the return)');
  -- the USD box: out 75 USD; it started empty, so it shows -75 USD (no RPC checks a box's balance before paying)
  return next is(tests.fcp_usd(c, '1113'), -75::numeric, 'fcp_03: the USD box paid 75 USD');
  return query select * from tests.fcp_ties(c, 'fcp_03: ');
end $$;

-- ------------------------------------------------------------------ fcp_04 the statement and the AP aging after the payment
create or replace function tests.test_fcp_04_statement_aging()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_cycle(tests.fcp_new('fcp04@example.test'), 3); c uuid := tests.fcp_k(r, 'company'); st jsonb; ag jsonb;
begin
  perform tests.as_user(tests.fcp_k(r, 'user'));
  st := public.supplier_statement(c, tests.fcp_k(r, 's'));
  ag := public.report_ap_aging(c, '{}'::jsonb);
  perform tests.as_postgres();
  -- supplier_statement of a USD supplier lists his USD lines: the invoice Cr 100, the return Dr 20, the payment Dr 80 (75 paid + 5 discount on
  -- ONE line); the 8,000 SDG line that brings the 2111 value back is not a USD line. owner 1.12 expects four rows (invoice, return, payment,
  -- discount): the code shows three, the discount inside the payment's 80.
  return next is((select string_agg((x ->> 'source_type') || ':' || (x ->> 'debit')::numeric || ':' || (x ->> 'credit')::numeric || ':' || (x ->> 'balance')::numeric,
                                     ' ' order by ord) from jsonb_array_elements(st -> 'rows') with ordinality t(x, ord)),
                 'purchase_invoice:0:100.0000:100.0000 purchase_return:20.0000:0:80.0000 voucher:80.0000:0:0.0000',
                 'fcp_04: the statement: invoice 100, return 20, payment 80 (the discount inside it); three rows');
  return next is((st ->> 'closing_balance')::numeric, 0::numeric, 'fcp_04: the statement closes at 0 (owner 1.12: 0)');
  -- report_ap_aging lists suppliers with owed > 0 or an advance: none; no totals row in any currency (owner 1.11: 0)
  return next is((jsonb_array_length(ag -> 'rows'), jsonb_array_length(ag -> 'totals')), (0, 0), 'fcp_04: the AP aging lists no supplier and no balance');
end $$;

-- ------------------------------------------------------------------ fcp_05 shortages to an order of 20, received 12 + 8
create or replace function tests.test_fcp_05_shortages_order_received()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_new('fcp05@example.test'); c uuid := tests.fcp_k(r, 'company'); b uuid := tests.fcp_k(r, 'b');
  x jsonb; po jsonb; o1 jsonb; o2 jsonb; v_d uuid;
begin
  perform tests.as_user(tests.fcp_k(r, 'user'));
  -- B was never bought: purchase_order_from_shortages has no last supplier for it (T5-4: the latest order line not cancelled or posted invoice
  -- line), so it makes NO order and lists B as unassigned; the screen says «order them by hand». The brief expected an order of 20 here.
  x := public.purchase_order_from_shortages(c, tests.fcp_k(r, 'w'));
  return next is((jsonb_array_length(x -> 'orders'), x -> 'unassigned'), (0, jsonb_build_array(b)),
                 'fcp_05: a short item never bought is listed as unassigned; no order is made');
  -- B gets a last supplier: an earlier order to the supplier, sent then closed unfilled (purchase_order_close: a sent order is closed, not
  -- cancelled, so it still names the supplier and is no longer «on order")
  po := public.purchase_order_save(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'lines', jsonb_build_array(
          jsonb_build_object('item_id', b, 'qty', 5))));
  perform public.purchase_order_save(c, jsonb_build_object('id', po ->> 'id', 'status', 'sent'));
  perform public.purchase_order_close(c, (po ->> 'id')::uuid, 'لم يورد المورد');
  x := public.purchase_order_from_shortages(c, tests.fcp_k(r, 'w'));
  return next is((jsonb_array_length(x -> 'orders'), x -> 'orders' -> 0 ->> 'supplier_id'), (1, r ->> 's'),
                 'fcp_05: with a last supplier, the shortages make one order for him');
  po := public.purchase_order_save(c, jsonb_build_object('id', x -> 'orders' -> 0 ->> 'id', 'status', 'sent'));
  -- R54: qty = minimum x 2 - balance = 10 x 2 - 0 = 20, rounded up for a unit without fractions (purchase_order_from_shortages)
  return next is(((po -> 'lines' -> 0 ->> 'qty')::numeric, po ->> 'source', po ->> 'currency'), (20::numeric, 'shortages'::text, 'USD'::text),
                 'fcp_05: an order of 10 x 2 - 0 = 20 B, from the shortages, in the supplier''s USD');
  -- a second run while the order is open orders nothing twice (on_order)
  x := public.purchase_order_from_shortages(c, tests.fcp_k(r, 'w'));
  return next is((jsonb_array_length(x -> 'orders'), x -> 'on_order'), (0, jsonb_build_array(b)), 'fcp_05: a second run: B is on order, nothing new');
  -- receipt 1: 12 x 10 USD, paid in cash from the USD box at today's rate 2,700 (12 x 10 x 2,700 = 324,000)
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'supplier_invoice_no', 'T-2',
           'lines', jsonb_build_array(jsonb_build_object('item_id', b, 'qty', 12, 'unit_cost', 10, 'order_line_id', po -> 'lines' -> 0 ->> 'line_id')),
           'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 120, 'cash_account_id', r ->> 'ubox')))) ->> 'id')::uuid;
  o1 := public.purchase_invoice_post(c, v_d, gen_random_uuid());
  perform tests.as_postgres();
  return next is(((select status from public.purchase_orders where id = (po ->> 'id')::uuid),
                  (select received_qty from public.purchase_order_lines where id = (po -> 'lines' -> 0 ->> 'line_id')::uuid)),
                 ('partly_received'::text, 12::numeric), 'fcp_05: 12 of 20 received: partly_received');
  return next is(tests.fcp_entry((o1 ->> 'entry_id')::uuid), '1141:324000.00:0.00,1113:0.00:324000.00:USD 120.00',
                 'fcp_05: paid in cash: Dr inventory 324,000 / Cr the USD box 120 USD; no supplier line');
  -- receipt 2: the other 8 (8 x 10 x 2,700 = 216,000)
  perform tests.as_user(tests.fcp_k(r, 'user'));
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'supplier_invoice_no', 'T-3',
           'lines', jsonb_build_array(jsonb_build_object('item_id', b, 'qty', 8, 'unit_cost', 10, 'order_line_id', po -> 'lines' -> 0 ->> 'line_id')),
           'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 80, 'cash_account_id', r ->> 'ubox')))) ->> 'id')::uuid;
  o2 := public.purchase_invoice_post(c, v_d, gen_random_uuid());
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = (po ->> 'id')::uuid), 'received', 'fcp_05: 12 + 8 = 20 received: the order is received');
  -- B: 12 + 8 = 20 on hand at 10 x 2,700 = 27,000
  return next is((tests.fcp_qty(b), tests.fcp_avg(b)), (20::numeric, 27000::numeric), 'fcp_05: B 20 on hand at 10 x 2,700 = 27,000');
  -- 20 >= the minimum 10: a third run finds nothing short
  perform tests.as_user(tests.fcp_k(r, 'user'));
  x := public.purchase_order_from_shortages(c, tests.fcp_k(r, 'w'));
  perform tests.as_postgres();
  return next is(x, '{"orders": [], "on_order": [], "unassigned": []}'::jsonb, 'fcp_05: nothing is short any more');
  return next is(tests.fcp_owed(c, tests.fcp_k(r, 's'), 'USD'), 0::numeric, 'fcp_05: the cash invoices leave the supplier at 0');
  return query select * from tests.fcp_ties(c, 'fcp_05: ');
end $$;

-- ------------------------------------------------------------------ fcp_06 the whole cycle: trial balance, aging, purchases summary
create or replace function tests.test_fcp_06_whole_cycle()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_cycle(tests.fcp_new('fcp06@example.test'), 3); c uuid := tests.fcp_k(r, 'company'); b uuid := tests.fcp_k(r, 'b');
  po jsonb; x jsonb; v_d uuid; tb jsonb; ag jsonb; ps jsonb;
begin
  -- step 4 as in fcp_05 (the earlier closed order, the shortages order, 12 + 8 paid in cash from the USD box)
  perform tests.as_user(tests.fcp_k(r, 'user'));
  po := public.purchase_order_save(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'lines', jsonb_build_array(
          jsonb_build_object('item_id', b, 'qty', 5))));
  perform public.purchase_order_save(c, jsonb_build_object('id', po ->> 'id', 'status', 'sent'));
  perform public.purchase_order_close(c, (po ->> 'id')::uuid, 'لم يورد المورد');
  x := public.purchase_order_from_shortages(c, tests.fcp_k(r, 'w'));
  po := public.purchase_order_save(c, jsonb_build_object('id', x -> 'orders' -> 0 ->> 'id', 'status', 'sent'));
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'lines', jsonb_build_array(
           jsonb_build_object('item_id', b, 'qty', 12, 'unit_cost', 10, 'order_line_id', po -> 'lines' -> 0 ->> 'line_id')),
           'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 120, 'cash_account_id', r ->> 'ubox')))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v_d, gen_random_uuid());
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'lines', jsonb_build_array(
           jsonb_build_object('item_id', b, 'qty', 8, 'unit_cost', 10, 'order_line_id', po -> 'lines' -> 0 ->> 'line_id')),
           'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 80, 'cash_account_id', r ->> 'ubox')))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v_d, gen_random_uuid());
  tb := public.report_trial_balance(c, jsonb_build_object('from', date_trunc('year', (r ->> 'd1')::date)::date, 'to', r ->> 'today'));
  ag := public.report_ap_aging(c, '{}'::jsonb);
  ps := public.report_purchases_summary(c, jsonb_build_object('group_by', 'supplier', 'from', r ->> 'd1', 'to', r ->> 'today'));
  perform tests.as_postgres();
  -- report_trial_balance (private.report_statement 'tb'): total debit = total credit (owner 6.1: balanced). The movements, in SDG:
  -- 286,000 + 52,000 + 5,200 + 216,000 + 8,000 + 324,000 + 216,000 = 1,107,200 on each side
  return next is(((tb -> 'totals' ->> 'balanced')::boolean, (tb -> 'totals' ->> 'debit')::numeric, (tb -> 'totals' ->> 'credit')::numeric),
                 (true, 1107200::numeric, 1107200::numeric), 'fcp_06: the trial balance balances: 1,107,200 = 1,107,200');
  -- the balances the cycle leaves, from the entries of fcp_01..fcp_05:
  -- 1141 inventory: A 8 x 28,600 = 228,800 + B 20 x 27,000 = 540,000 => 768,800 (owner 6.6 counts kilos only)
  return next is(tests.fcp_bal(c, '1141'), 768800::numeric, 'fcp_06: inventory 8 x 28,600 + 20 x 27,000 = 768,800');
  -- 1111 the SDG box: - 26,000 (the freight); 1113 the USD box: - 75 - 120 - 80 = - 275 USD = - (202,500 + 324,000 + 216,000) = - 742,500
  return next is((tests.fcp_bal(c, '1111'), tests.fcp_usd(c, '1113'), tests.fcp_bal(c, '1113')), (-26000::numeric, -275::numeric, -742500::numeric),
                 'fcp_06: the SDG box -26,000; the USD box -275 USD (-742,500 SDG); both started empty');
  -- 2111 the supplier at 0; 5111 5,200 (the return); 5511 8,000 (fx loss); 4214 -13,500 (the discount, a credit)
  return next is((tests.fcp_bal(c, '2111'), tests.fcp_bal(c, '5111'), tests.fcp_bal(c, '5511'), tests.fcp_bal(c, '4214')),
                 (0::numeric, 5200::numeric, 8000::numeric, -13500::numeric), 'fcp_06: 2111 0, 5111 5,200, 5511 8,000, 4214 -13,500');
  return next is((jsonb_array_length(ag -> 'rows'), jsonb_array_length(ag -> 'totals')), (0, 0), 'fcp_06: the AP aging shows no balance');
  -- report_purchases_summary by supplier counts posted invoices at total_base (SDG): 260,000 + 324,000 + 216,000 = 800,000; returns 52,000.
  -- (owner 6.4 expects the supplier's figures in USD; the report is in SDG: here 100 + 120 + 80 = 300 USD and 20 USD of returns)
  return next is(((ps -> 'rows' -> 0 ->> 'invoices')::int, (ps -> 'rows' -> 0 ->> 'purchases')::numeric, (ps -> 'rows' -> 0 ->> 'returns')::numeric,
                  (ps -> 'rows' -> 0 ->> 'net')::numeric), (3, 800000::numeric, 52000::numeric, 748000::numeric),
                 'fcp_06: purchases by supplier in SDG: 3 invoices, 800,000, returns 52,000, net 748,000');
  return query select * from tests.fcp_ties(c, 'fcp_06: ');
end $$;

-- ------------------------------------------------------------------ fcp_07 the owner's manual trial with his own inputs
-- tasks/T007-manual-trial.md: rate 2,500 (0.2), «سكر تجربة» = item A, 1.2 100 kg x 2 USD on credit, 1.3 freight 50,000 (paid in cash), 1.7 return
-- 10, 1.10 pay 170 USD from the USD box + 10 discount, 2.1 minimum 200, 2.3 an order of 120 x 2 USD, 2.4/2.5 invoices of 70 and 50 from the
-- order (on credit). Everything on one day (today), as he would do it. A piece stands in for the kilo (the figures do not depend on the unit).
create or replace function tests.test_fcp_07_owner_trial()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.fcp_new('fcp07@example.test', 2500, 2500, 0, 0); c uuid := tests.fcp_k(r, 'company'); a uuid := tests.fcp_k(r, 'a');
  v_d uuid; o jsonb; x jsonb; p jsonb; po jsonb; ps jsonb;
begin
  perform tests.as_user(tests.fcp_k(r, 'user'));
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'supplier_invoice_no', 'T-1',
           'lines', jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 100, 'unit_cost', 2)),
           'extra_costs', jsonb_build_array(jsonb_build_object('description', 'نقل', 'amount', 50000, 'paid_by', 'cash', 'cash_account_id', r ->> 'box')))) ->> 'id')::uuid;
  o := public.purchase_invoice_post(c, v_d, gen_random_uuid());
  -- 1.2: 100 x 2 = 200 USD, due in 30 days (owner: the same)
  return next is(((o ->> 'total')::numeric, (o ->> 'due_date')::date), (200::numeric, (r ->> 'today')::date + 30), 'fcp_07 1.2: 200 USD, due in 30 days');
  -- 1.5: (200 x 2,500 + 50,000) / 100 = 5,500 (owner: 5,500)
  return next is((o -> 'lines' -> 0 ->> 'unit_cost_base')::numeric, 5500::numeric, 'fcp_07 1.5: the kilo costs (200 x 2,500 + 50,000) / 100 = 5,500');
  x := public.purchase_return_post(c, jsonb_build_object('invoice_id', o ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', o -> 'lines' -> 0 ->> 'line_id', 'qty', 10))), gen_random_uuid());
  -- 1.7/1.8: 10 x 2 = 20 USD at 2,500 = 50,000; the goods leave at 10 x 5,500 = 55,000, so 5,000 (the freight of 10 kg) goes to 5111
  -- (the owner's trial does not say where the 5,000 goes); 90 on hand (owner: 90)
  return next is(((x ->> 'total')::numeric, (x ->> 'inventory_amount')::numeric, (x ->> 'cogs_amount')::numeric, tests.fcp_qty(a)),
                 (20::numeric, 55000::numeric, -5000::numeric, 90::numeric), 'fcp_07 1.7/1.8: 20 USD back, 55,000 out of stock, 5,000 to 5111, 90 left');
  return next is(tests.fcp_owed(c, tests.fcp_k(r, 's'), 'USD'), 180::numeric, 'fcp_07 1.9: we owe 200 - 20 = 180 USD (owner: 180)');
  p := public.supplier_payment_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', r ->> 's', 'cash_account_id', r ->> 'ubox',
         'amount', 170, 'discount_earned', 10));
  -- 1.10: one rate all day, so no currency difference: Dr 2111 180 USD (450,000) / Cr the USD box 170 USD (425,000) / Cr 4214 10 USD (25,000)
  return next is(tests.fcp_entry((p ->> 'journal_entry_id')::uuid), '2111:450000.00:0.00:USD 180.00,1113:0.00:425000.00:USD 170.00,4214:0.00:25000.00:USD 10.00',
                 'fcp_07 1.10: Dr 2111 180 USD / Cr the USD box 170 USD / Cr 4214 10 USD; no 5511 line');
  return next is(tests.fcp_owed(c, tests.fcp_k(r, 's'), 'USD'), 0::numeric, 'fcp_07 1.11: the supplier at 0 (owner: 0)');
  -- 1.12: the statement has three rows (invoice, return, payment of 180 = 170 + 10); owner: four (the discount as its own row)
  return next is(jsonb_array_length(public.supplier_statement(c, tests.fcp_k(r, 's')) -> 'rows'), 3,
                 'fcp_07 1.12: three statement rows, the discount inside the payment (owner: four)');
  -- 2.1/2.2: minimum 200, balance 90: the shortages propose 200 x 2 - 90 = 310 for the last supplier (owner: «it proposes» the item; he then
  -- types 120 in 2.3)
  perform public.item_upsert(c, jsonb_build_object('id', a, 'min_stock', 200));
  x := public.purchase_order_from_shortages(c, tests.fcp_k(r, 'w'));
  po := public.purchase_order_save(c, jsonb_build_object('id', x -> 'orders' -> 0 ->> 'id'));
  return next is((x -> 'orders' -> 0 ->> 'supplier_id', (po -> 'lines' -> 0 ->> 'qty')::numeric), (r ->> 's', 310::numeric),
                 'fcp_07 2.2: the shortages order 200 x 2 - 90 = 310 from the last supplier');
  -- 2.3: he makes it 120 x 2 USD and sends it
  po := public.purchase_order_save(c, jsonb_build_object('id', po ->> 'id', 'status', 'sent', 'lines', jsonb_build_array(
          jsonb_build_object('item_id', a, 'qty', 120, 'unit_cost', 2))));
  return next is((po ->> 'status', (po -> 'lines' -> 0 ->> 'qty')::numeric), ('sent'::text, 120::numeric), 'fcp_07 2.3: the order of 120 is sent (owner: «مُرسَل»)');
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'lines', jsonb_build_array(
           jsonb_build_object('item_id', a, 'qty', 70, 'unit_cost', 2, 'order_line_id', po -> 'lines' -> 0 ->> 'line_id')))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v_d, gen_random_uuid());
  return next is((select status from public.purchase_orders where id = (po ->> 'id')::uuid), 'partly_received', 'fcp_07 2.4: 70 of 120: partly_received');
  v_d := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's', 'lines', jsonb_build_array(
           jsonb_build_object('item_id', a, 'qty', 50, 'unit_cost', 2, 'order_line_id', po -> 'lines' -> 0 ->> 'line_id')))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v_d, gen_random_uuid());
  -- 2.5: the status the code writes is «received» (the screen's label for it is the owner's «مكتمل»)
  return next is((select status from public.purchase_orders where id = (po ->> 'id')::uuid), 'received', 'fcp_07 2.5: 70 + 50 = 120: received');
  -- 2.6 / 6.6: 90 + 70 + 50 = 210 on hand (owner: 210)
  return next is(tests.fcp_qty(a), 210::numeric, 'fcp_07 2.6/6.6: 210 on hand');
  -- 6.2: the USD box paid 170 USD (owner: 170 less)
  return next is(tests.fcp_usd(c, '1113'), -170::numeric, 'fcp_07 6.2: the USD box is 170 USD lower');
  -- 6.3 (purchases part): the SDG box paid the 50,000 of freight
  return next is(tests.fcp_bal(c, '1111'), -50000::numeric, 'fcp_07 6.3: the SDG box is 50,000 lower (the freight)');
  -- 6.4: report_purchases_summary is in SDG (total_base): (200 + 140 + 100) x 2,500 = 1,100,000; returns 20 x 2,500 = 50,000
  -- (owner: 440 USD and 20 USD, the same amounts in the supplier's currency)
  ps := public.report_purchases_summary(c, jsonb_build_object('group_by', 'supplier', 'from', r ->> 'today', 'to', r ->> 'today'));
  return next is(((ps -> 'rows' -> 0 ->> 'purchases')::numeric, (ps -> 'rows' -> 0 ->> 'returns')::numeric), (1100000::numeric, 50000::numeric),
                 'fcp_07 6.4: purchases 1,100,000 SDG (= 440 USD), returns 50,000 SDG (= 20 USD)');
  perform tests.as_postgres();
  -- 6.1: the trial balance balances
  perform tests.as_user(tests.fcp_k(r, 'user'));
  return next is((public.report_trial_balance(c, jsonb_build_object('from', date_trunc('year', (r ->> 'today')::date)::date, 'to', r ->> 'today'))
                    -> 'totals' ->> 'balanced')::boolean, true, 'fcp_07 6.1: the trial balance balances');
  return query select * from tests.fcp_ties(c, 'fcp_07: ');
end $$;
