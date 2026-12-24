-- T009 PR C (migration 20270123000021): the proof that the supplier's invoice date moves due dates and what the aging counts from them, and no figure,
-- entry, rate, period, stock cost or report. Fixtures: tests.ppay_new (purchases_payments), tests.pin_*, tests.sinv_sell.

-- ------------------------------------------------------------------ 05 the proof: the same purchase with and without the date
-- One purchase, recorded p_back days ago, posted inside a block that is undone; what it left behind, with every id written as # (the ids are new each time)
-- and every row in a fixed order. `due` = the due dates and what the aging counts from them; `rest` = everything else: the journal, the stock and its cost,
-- the payments, the balances, the numbers, the reports.
create or replace function tests.t9c_book(r jsonb, p_sup text, p_back int, p_extra jsonb)
returns jsonb language plpgsql as $$
declare
  c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date; v jsonb; f jsonb; ap jsonb; d text; k text; v_id uuid;
  c_u constant text := '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
  c_due constant text[] := array['due_date', 'effective_due_date', 'days_past_due', 'not_due', 'due_7d', 'd0_30', 'd31_60', 'd61_90', 'd90_plus', 'd91_plus', 'overdue'];
begin
  begin
    v_id := tests.pin_draft(r, 'user', tests.pin_pl(r, p_sup, jsonb_build_array(tests.pin_l(a, 4, 12.5)), jsonb_build_object('invoice_date', td - p_back,
              'extra_costs', jsonb_build_array(jsonb_build_object('description', 'ترحيل', 'amount', 7, 'paid_by', 'cash')))) || p_extra);
    perform tests.pin_post(r, 'user', v_id);
    perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 3, 40)));       -- the cost that leaves afterwards is the same too
    -- the supplier without terms owes 40 from before: a payment on account of 50 takes that first and 10 of this one, with his date or without it
    if p_sup = 's0' then perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', r -> p_sup, 'cash_account_id', r -> 'box', 'amount', 50)); end if;
    perform tests.as_user(tests.tr_k(r, 'user'));
    ap := public.report_ap_aging(c, jsonb_build_object('supplier_id', r -> p_sup));
    perform tests.as_postgres();
    -- the reports and statements a purchase or its sale reaches
    perform tests.as_user(tests.tr_k(r, 'user'));
    f := jsonb_build_object('ar', public.report_ar_aging(c), 'cust', public.customer_statement(c, tests.tr_k(r, 'cash_cust'), null, null), 'sup', public.supplier_statement(c, tests.tr_k(r, p_sup), null, null));
    f := f || jsonb_build_object('trial', public.report_trial_balance(c), 'income', public.report_income_statement(c, jsonb_build_object('from', td - 90, 'to', td)),
                                 'sheet', public.report_balance_sheet(c), 'stock', public.report_stock_valuation(c), 'dash', public.report_owner_dashboard(c) - 'payables_due_7d');
    -- two documents of one instant stand in the order of their ids: put in a fixed one
    f := jsonb_set(f, '{dash,recent}', (select jsonb_agg(x - 'id' order by x ->> 'number') from jsonb_array_elements(f #> '{dash,recent}') x));
    foreach k in array array['day', 'item', 'supplier'] loop
      f := f || jsonb_build_object('p_' || k, public.report_purchases_summary(c, jsonb_build_object('group_by', k)));
    end loop;
    foreach k in array array['day', 'item', 'payment_method'] loop
      f := f || jsonb_build_object('s_' || k, public.report_sales_summary(c, jsonb_build_object('group_by', k)));
    end loop;
    perform tests.as_postgres();
    select f || jsonb_build_object(
             'entries', (select jsonb_agg(x order by x::text) from (select regexp_replace((to_jsonb(e) - 'posted_at')::text, c_u, '#', 'g')::jsonb x from public.journal_entries e where e.company_id = c) s),
             'lines', (select jsonb_agg(x order by x::text) from (select regexp_replace(to_jsonb(l)::text, c_u, '#', 'g')::jsonb x from public.journal_lines l where l.company_id = c) s),
             'moves', (select jsonb_agg(x order by x::text) from (select regexp_replace((to_jsonb(m) || to_jsonb(k2))::text, c_u, '#', 'g')::jsonb - array['created_at', 'move_date', 'updated_at'] x
                         from public.stock_moves m join public.stock_move_costs k2 on k2.move_id = m.id where m.company_id = c) s),
             'pays', (select jsonb_agg(x order by x::text) from (select regexp_replace(to_jsonb(p)::text, c_u, '#', 'g')::jsonb x from public.document_payments p where p.company_id = c) s),
             'doc', (select to_jsonb(i) - array['due_date', 'known_due_date', 'supplier_invoice_date', 'request_hash', 'updated_at', 'created_at', 'posted_at'] from public.purchase_invoices i where i.id = v_id),
             'took', (select jsonb_agg(jsonb_build_object('no', p.number, 'amount', a2.amount) order by p.number) from public.voucher_allocations a2 join public.purchase_invoices p on p.id = a2.document_id where a2.company_id = c),
             'periods', (select jsonb_agg(jsonb_build_object('p', fp.start_date, 'n', (select count(*) from public.journal_entries e where e.company_id = c and e.entry_date between fp.start_date and fp.end_date)) order by fp.start_date) from public.fiscal_periods fp where fp.company_id = c),
             'ap_owed', (select jsonb_agg((x - c_due - 'items') || jsonb_build_object('items', (select jsonb_agg(y - c_due order by y::text) from jsonb_array_elements(x -> 'items') y)) order by x ->> 'supplier_id') from jsonb_array_elements(ap -> 'rows') x),
             'ap_totals', (select jsonb_agg(t - c_due) from jsonb_array_elements(ap -> 'totals') t))
      into f;
    raise exception using errcode = 'P0999', message = 'undo', detail = jsonb_build_object('rest', regexp_replace(f::text, c_u, '#', 'g')::jsonb,
      'due', (select jsonb_agg(jsonb_build_object('due', y ->> 'due_date', 'shown', y ->> 'effective_due_date', 'past', y ->> 'days_past_due', 'owed', y -> 'owed')) from jsonb_array_elements(ap -> 'rows') x, jsonb_array_elements(x -> 'items') y
               where x ->> 'supplier_id' = r ->> p_sup))::text;
  exception when sqlstate 'P0999' then
    get stacked diagnostics d = pg_exception_detail;
  end;
  perform tests.as_postgres();
  return d::jsonb;
end $$;
create or replace function tests.test_t9c_05_figures()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('t9c05@x.test'); c uuid := tests.tr_k(r, 'company'); td date := (r ->> 'today')::date; s text; w0 jsonb; w1 jsonb; w2 jsonb; k text;
begin
  perform tests.dd_cover(c, td - 80);
  perform tests.as_postgres();
  -- another dollar rate on the supplier's day than on the day of recording: a rate taken by the wrong date would show
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', 1000, now() - interval '75 days'), (c, 'USD', 2000, now() - interval '20 days');
  update public.suppliers set payment_terms_days = 30 where id = tests.tr_k(r, 's2');
  r := r || jsonb_build_object('s0', tests.ppay_sup(r, 'مورد بلا مدة'));
  perform tests.ppay_inv(r, tests.tr_k(r, 's0'), 1, 40, jsonb_build_object('invoice_date', td - 15));
  foreach s in array array['s0', 's1', 's2'] loop
    w0 := tests.t9c_book(r, s, 10, '{}');
    return next ok(jsonb_array_length(w0 #> '{rest,entries}') > 0 and jsonb_array_length(w0 #> '{rest,moves}') > 0 and w0 #> '{rest,ap_owed}' <> 'null', s || ': the snapshot holds the journal, the stock and the debts');
    return next is(tests.t9c_book(r, s, 10, '{}'), w0, s || ': two bookings of one purchase read the same (the snapshot is fit to compare)');
    w1 := tests.t9c_book(r, s, 10, jsonb_build_object('supplier_invoice_date', td - 60));
    for k in select jsonb_object_keys(w0 -> 'rest') loop
      return next is(w1 -> 'rest' -> k, w0 -> 'rest' -> k, s || ' with the supplier''s date, unchanged: ' || k);
    end loop;
    if s = 's0' then
      return next is((w0 #>> '{due,0,due}', w0 #>> '{due,0,shown}', w0 #>> '{due,0,past}', w1 #>> '{due,0,due}', w1 #>> '{due,0,shown}', w1 #>> '{due,0,past}', w1 #> '{due,0,owed}'),
                     (null::text, null::text, '10'::text, null::text, (td - 60)::text, '60'::text, w0 #> '{due,0,owed}'), 's0: no terms: the aging alone moves, no due date is stored');
      return next is((select string_agg(trim_scale((x ->> 'amount')::numeric)::text, ', ' order by x ->> 'no') from jsonb_array_elements(w1 #> '{rest,took}') x), '40, 10', 's0: the payment on account takes the older debt first');
    else
    return next is((w0 #>> '{due,0,due}', w0 #>> '{due,0,past}', w1 #>> '{due,0,due}', w1 #>> '{due,0,past}', w1 #> '{due,0,owed}'),
                   ((td + 20)::text, '-20'::text, (td - 30)::text, '30'::text, w0 #> '{due,0,owed}'), s || ': the due date alone moves, and the aging with it; what is owed does not');
    end if;
    -- the difference the test would see: another RECORDING date does change the figures
    w2 := tests.t9c_book(r, s, 60, '{}');
    return next isnt(w2 #> '{rest,entries}', w0 #> '{rest,entries}', s || ': (another recording date is seen by this comparison)');
  end loop;
end $$;
