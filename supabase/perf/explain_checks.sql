-- T005 Task 13: the measured paths on the year of data of supabase/perf/seed_large.sql. Read by scripts/perf-check.ts (LOCAL databases only).
-- One check = a header line, then ONE statement (to the next header or the end of the file):
--   -- @check <name> | as=<perf.k user: owner, mgr, cs, hr, acc, ext> | budget_ms=<n> | kind=<report | payroll | list | write>
-- Each check runs in its own transaction that is ROLLED BACK (the write checks change nothing), as role `authenticated` with the claims of the
-- user (sub, role; no aal claim = a password-only session), exactly what PostgREST does for an RPC or a table read. perf-check.ts fails on:
--   * a Seq Scan on journal_lines, stock_moves, sales_invoices, purchase_invoices or audit.log in ANY plan the check runs (the top statement,
--     and every statement inside the functions it calls: auto_explain with log_nested_statements). The plan pass runs with
--     enable_seqscan = off, so what is left is a statement NO index can serve (the fixture is one company: for a whole-year report the
--     planner rightly reads a table whole, which a plain EXPLAIN cannot tell from a missing index; see scripts/perf-check.ts);
--   * a check above its budget (median of 3 timed runs after one warm-up): a report 3 s, a payroll run 5 s (the brief); the lists and writes
--     take the report's 3 s (the brief names no other bound).
-- The fixture's ids come from perf.k (company, users, and what the seed picked at its end: the MAIN SDG box and its account, the credit
-- customer, the SDG supplier and the item with the most documents), so a check measures only its own statement;
-- the year is (current_date - 364 .. current_date), the seed's window.

-- ============================================================== accounting
-- @check report_trial_balance | as=owner | budget_ms=3000 | kind=report
select public.report_trial_balance(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check report_income_statement | as=owner | budget_ms=3000 | kind=report
select public.report_income_statement(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check report_balance_sheet | as=owner | budget_ms=3000 | kind=report
select public.report_balance_sheet(perf.k('company'), jsonb_build_object('as_of', current_date));

-- @check report_general_ledger_box_owner | as=owner | budget_ms=3000 | kind=report
select public.report_general_ledger(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date,
  'account_id', perf.k('box_account')));

-- @check report_general_ledger_box_mgr_hidden | as=mgr | budget_ms=3000 | kind=report
select public.report_general_ledger(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date,
  'account_id', perf.k('box_account')));

-- @check report_general_ledger_box_cost_restricted | as=ext | budget_ms=3000 | kind=report
select public.report_general_ledger(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'account_id', perf.k('box_account')));

-- @check report_cash_movement | as=owner | budget_ms=3000 | kind=report
select public.report_cash_movement(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check journal_entries_list | as=acc | budget_ms=3000 | kind=list
select id, number, entry_date, status, source_type, description from public.journal_entries
 where company_id = perf.k('company') order by entry_date desc, created_at desc limit 100;

-- @check vouchers_list_mgr_hidden | as=mgr | budget_ms=3000 | kind=list
select id, number, type, voucher_date, status, amount from public.vouchers
 where company_id = perf.k('company') and status <> 'draft' order by voucher_date desc, created_at desc limit 100;

-- @check vouchers_list_acc | as=acc | budget_ms=3000 | kind=list
select id, number, type, voucher_date, status, amount from public.vouchers
 where company_id = perf.k('company') and status <> 'draft' order by voucher_date desc, created_at desc limit 100;

-- @check audit_log_list | as=owner | budget_ms=3000 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{}');

-- T014-5: the log as operations, with budgets of its own (measured on two cores after nine calls: 36, 138, 262, 46 ms; the hidden number 345, the absent one 324, a hidden kind 37, entries 2,000 to 2,700, 6 ms)
-- @check audit_operations | as=owner | budget_ms=1000 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations"}');

-- @check audit_operations_restricted | as=ext | budget_ms=2000 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations"}');

-- @check audit_operations_type | as=owner | budget_ms=1000 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations", "table_name": "purchase_invoices"}');

-- @check audit_operations_number | as=owner | budget_ms=1500 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), jsonb_build_object('view', 'operations', 'number', (select min(number) from public.sales_invoices where company_id = perf.k('company'))));

-- a reader without the cost right: a number he may not read, a prefix every hidden purchase has, a number that was never given, a kind that is hidden, one that
-- never leads. The first three cost the same: the hiding comes before the search (review A5: 16.6 s against 0.11 s, past the 8 s limit of a request)
-- @check audit_operations_hidden_number | as=ext | budget_ms=1500 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations", "number": "PUR-"}');

-- @check audit_operations_absent_number | as=ext | budget_ms=1500 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations", "number": "ZZZ-"}');

-- @check audit_operations_hidden_type | as=ext | budget_ms=200 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations", "table_name": "purchase_invoice_lines"}');

-- @check audit_operations_entries_restricted | as=ext | budget_ms=3000 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations", "table_name": "journal_entries"}');

-- @check audit_operations_member_without_rows | as=owner | budget_ms=500 | kind=list | calls=9
select public.audit_log_list(perf.k('company'), '{"view": "operations", "user_id": "00000000-0000-4000-8000-000000000001"}');

-- ============================================================== stock
-- balances, valuation and negative stock have budgets of their own (T012 fix round 2): the brief's 3 s let them grow from 180, 90 and 2 ms to 1,050, 650 and 630 ms unseen.
-- About three times what they take on the harness, below what they took then; the negative-stock one is small and gets more room
-- @check report_stock_balances | as=owner | budget_ms=600 | kind=report
select public.report_stock_balances(perf.k('company'), '{}');

-- @check report_stock_valuation | as=owner | budget_ms=300 | kind=report
select public.report_stock_valuation(perf.k('company'), '{}');

-- @check report_negative_stock | as=owner | budget_ms=100 | kind=report
select public.report_negative_stock(perf.k('company'), '{}');

-- @check report_item_card | as=owner | budget_ms=3000 | kind=report
select public.report_item_card(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date,
  'item_id', perf.k('busy_item')));

-- @check report_low_stock | as=owner | budget_ms=3000 | kind=report
select public.report_low_stock(perf.k('company'), '{}');

-- @check report_slow_moving | as=owner | budget_ms=3000 | kind=report
select public.report_slow_moving(perf.k('company'), '{}');

-- the stock slips (T011): the first page, one item, filters that find little or nothing in the whole year, and a part of a number
-- @check stock_slips_first_page | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check stock_slips_item | as=mgr | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'item_id', perf.k('busy_item'), 'limit', 500));

-- @check stock_slips_rare_source | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'source', 'write_off'));

-- @check stock_slips_user_without_moves | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'user_id', perf.k('cs')));

-- @check stock_slips_till_shifts | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'source', 'pos'));

-- @check stock_slips_number_part | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), '{"number": "00123"}');

-- the deliveries (T012): a thousand sales for later delivery, two thirds of them open; the form and the note are of an invoice of 60 lines
-- @check report_undelivered_sales | as=owner | budget_ms=3000 | kind=report
select public.report_undelivered_sales(perf.k('company'), '{"limit":500}');

-- @check report_undelivered_sales_item | as=mgr | budget_ms=3000 | kind=report
select public.report_undelivered_sales(perf.k('company'), jsonb_build_object('item_id', perf.k('busy_item')));

-- @check delivery_load | as=mgr | budget_ms=3000 | kind=list
select public.delivery_load(perf.k('company'), perf.k('later_invoice'));

-- @check delivery_note_post_60_lines | as=owner | budget_ms=3000 | kind=write
select public.delivery_note_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('later_invoice'), 'warehouse_id', perf.k('main_wh'),
  'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', l.id, 'qty', 1)) from public.sales_invoice_lines l where l.company_id = perf.k('company') and l.invoice_id = perf.k('later_invoice'))));

-- the purchases received later (T013): five hundred of 20 lines, two thirds of them open; the form and the notes are of one of 200 lines and one of 20
-- @check report_unreceived_purchases | as=owner | budget_ms=1000 | kind=report
select public.report_unreceived_purchases(perf.k('company'), '{"limit":500}');

-- @check report_unreceived_purchases_item | as=mgr | budget_ms=1000 | kind=report
select public.report_unreceived_purchases(perf.k('company'), jsonb_build_object('item_id', perf.k('busy_item')));

-- @check receipt_load | as=mgr | budget_ms=300 | kind=list
select public.receipt_load(perf.k('company'), perf.k('later_purchase'));

-- @check receipt_note_post_200_lines | as=owner | budget_ms=3000 | kind=write
select public.receipt_note_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('later_purchase'), 'warehouse_id', perf.k('main_wh'),
  'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', l.id, 'qty', 1)) from public.purchase_invoice_lines l where l.company_id = perf.k('company') and l.invoice_id = perf.k('later_purchase'))));

-- @check receipt_note_post_20_lines | as=owner | budget_ms=800 | kind=write | calls=9
select public.receipt_note_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('later_purchase_20'), 'warehouse_id', perf.k('main_wh'),
  'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', l.id, 'qty', 1)) from public.purchase_invoice_lines l where l.company_id = perf.k('company') and l.invoice_id = perf.k('later_purchase_20'))));

-- a claim on what will not come, of a purchase received in half (T013 PR 3), and the cancel of one
-- @check purchase_claim_post_200_lines | as=owner | budget_ms=1500 | kind=write
select public.purchase_claim_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('claim_purchase'),
  'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', l.id, 'qty', 1, 'reason', 'missing')) from public.purchase_invoice_lines l where l.company_id = perf.k('company') and l.invoice_id = perf.k('claim_purchase'))));

-- @check purchase_claim_cancel_200_lines | as=owner | budget_ms=1500 | kind=write
select public.purchase_claim_cancel(perf.k('company'), perf.k('standing_claim'), 'perf', gen_random_uuid());

-- @check purchase_claim_post_20_lines | as=owner | budget_ms=800 | kind=write | calls=9
select public.purchase_claim_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('claim_purchase_20'),
  'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', l.id, 'qty', 1, 'reason', 'missing')) from public.purchase_invoice_lines l where l.company_id = perf.k('company') and l.invoice_id = perf.k('claim_purchase_20'))));

-- a claim that asks for the freight of 200 lines too (T013 PR 5a)
-- @check purchase_claim_post_200_lines_expenses | as=owner | budget_ms=1500 | kind=write
select public.purchase_claim_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('claim_import'), 'includes_expenses', true,
  'lines', (select jsonb_agg(jsonb_build_object('invoice_line_id', l.id, 'qty', 1, 'reason', 'missing')) from public.purchase_invoice_lines l where l.company_id = perf.k('company') and l.invoice_id = perf.k('claim_import'))));

-- five expenses distributed over a purchase of 200 lines received in half (T013 PR 4a), the cancel of one, what a page of the invoice reads, and the report
-- @check expense_distribution_post_200_lines | as=owner | budget_ms=1500 | kind=write | calls=9
select public.expense_distribution_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', perf.k('import_purchase'),
  'sources', (select jsonb_agg(jsonb_build_object('journal_line_id', x.line_id, 'basis', case when x.n % 2 = 0 then 'value' else 'quantity' end, 'amount_base', 50.01) order by x.n) from perf.import_expense x where x.n <= 5)));

-- @check expense_distribution_cancel_200_lines | as=owner | budget_ms=1500 | kind=write
select public.expense_distribution_cancel(perf.k('company'), perf.k('standing_distribution'), 'perf', gen_random_uuid());

-- @check expense_distributions_read | as=owner | budget_ms=1000 | kind=list
select public.expense_distributions_read(perf.k('company'), jsonb_build_object('invoice_id', perf.k('import_purchase')));

-- @check report_unallocated_import_expenses | as=owner | budget_ms=1000 | kind=report
select public.report_unallocated_import_expenses(perf.k('company'), '{}');

-- the cost sheet of a shipment of 200 lines, and the report of import expenses by shipment, the grouping that reads most (T013 PR 5b)
-- @check report_import_costs | as=owner | budget_ms=1000 | kind=report | calls=9
select public.report_import_costs(perf.k('company'), perf.k('claim_import'));

-- @check report_import_expenses | as=owner | budget_ms=1000 | kind=report | calls=9
select public.report_import_expenses(perf.k('company'), '{"group_by": "invoice", "limit": 200}');

-- @check import_expense_post_bill | as=owner | budget_ms=300 | kind=write | calls=9
select public.import_expense_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'account_id', perf.k('import_account'), 'currency', 'SDG', 'amount', 500, 'tax_amount', 85,
  'payee', jsonb_build_object('type', 'supplier', 'supplier_id', perf.k('bill_supplier'), 'branch_id', perf.k('main_branch'))));

-- @check supplier_payment_names_a_bill | as=owner | budget_ms=500 | kind=write
select public.supplier_payment_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'currency', 'SDG', 'amount', 100, 'cash_account_id', perf.k('box'), 'supplier_id', perf.k('bill_supplier'),
  'allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', perf.k('bill_line'), 'amount', 100))));

-- @check stock_slips_receipt_notes | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'source', 'receipt_note'));

-- @check stock_slips_delivery_notes | as=owner | budget_ms=3000 | kind=list
select public.report_stock_slips(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date, 'source', 'delivery_note'));

-- ============================================================== sales
-- @check sales_invoices_list | as=owner | budget_ms=3000 | kind=list
select id, number, status, customer_id, invoice_date, total, balance_due from public.sales_invoices
 where company_id = perf.k('company') and status <> 'draft' order by posted_at desc nulls last limit 100;

-- @check report_sales_summary | as=owner | budget_ms=3000 | kind=report
select public.report_sales_summary(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check report_item_profitability | as=owner | budget_ms=3000 | kind=report | calls=9
select public.report_item_profitability(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check report_ar_aging | as=owner | budget_ms=3000 | kind=report
select public.report_ar_aging(perf.k('company'), '{}');

-- @check customer_statement | as=owner | budget_ms=3000 | kind=report
select public.customer_statement(perf.k('company'),
  perf.k('busy_customer'), current_date - 364, current_date);

-- @check customer_receipt_auto_allocation | as=owner | budget_ms=3000 | kind=write
select public.customer_receipt_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'currency', 'SDG', 'amount', 50000,
  'cash_account_id', perf.k('box'),
  'customer_id', perf.k('busy_customer')));

-- @check report_owner_dashboard | as=owner | budget_ms=3000 | kind=report
select public.report_owner_dashboard(perf.k('company'), '{}');

-- the restricted callers (fix round 1, m6): the branch manager (one branch, no payroll rights) and the external accountant whose cost view
-- the owner revoked (O5) take report_scope_restricted's new branch. report_ap_aging has no such variant: it refuses both (purchases are
-- cost: INSUFFICIENT_PERMISSION inventory.cost.view for the external accountant, purchases.payment.post for the branch manager).
-- @check report_owner_dashboard_mgr | as=mgr | budget_ms=3000 | kind=report
select public.report_owner_dashboard(perf.k('company'), '{}');

-- @check report_owner_dashboard_cost_restricted | as=ext | budget_ms=3000 | kind=report
select public.report_owner_dashboard(perf.k('company'), '{}');

-- @check report_ar_aging_mgr | as=mgr | budget_ms=3000 | kind=report
select public.report_ar_aging(perf.k('company'), '{}');

-- @check report_ar_aging_cost_restricted | as=ext | budget_ms=3000 | kind=report
select public.report_ar_aging(perf.k('company'), '{}');

-- ============================================================== purchases
-- @check purchase_invoices_list | as=owner | budget_ms=3000 | kind=list
select id, number, status, supplier_id, invoice_date, total, balance_due from public.purchase_invoices
 where company_id = perf.k('company') and status <> 'draft' order by created_at desc limit 100;

-- @check report_ap_aging | as=owner | budget_ms=3000 | kind=report
select public.report_ap_aging(perf.k('company'), '{}');

-- @check report_purchases_summary | as=owner | budget_ms=3000 | kind=report
select public.report_purchases_summary(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));

-- @check supplier_statement | as=owner | budget_ms=3000 | kind=report
select public.supplier_statement(perf.k('company'),
  perf.k('busy_supplier'), current_date - 364, current_date);

-- @check supplier_payment_auto_allocation | as=owner | budget_ms=3000 | kind=write
select public.supplier_payment_post(perf.k('company'), jsonb_build_object('request_id', gen_random_uuid(), 'currency', 'SDG', 'amount', 2000000, 'confirm_surplus', 2000000,
  'cash_account_id', perf.k('box'),
  'supplier_id', perf.k('busy_supplier')));

-- ============================================================== payroll
-- @check payroll_run_create_50 | as=hr | budget_ms=5000 | kind=payroll
select public.payroll_run_create(perf.k('company'), date_trunc('month', current_date)::date, null);

-- @check report_payroll_summary | as=owner | budget_ms=3000 | kind=report
select public.report_payroll_summary(perf.k('company'), jsonb_build_object('from', current_date - 364, 'to', current_date));
