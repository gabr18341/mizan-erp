-- T002 final review fix wave: RLS by permission on the books (I1), chart shape (I2), tax accounts (I3), cash boxes on their
-- own branch (I4), settlement residual and lock order (S1), expense categories and P&L currency (S2), branch_upsert on a
-- company without a chart (C1) and the branch_upsert lock mode (I7).
-- Uses tests.acc_* (accounts.test.sql), tests.jv_* (journals.test.sql), tests.vc_* (vouchers.test.sql), tests.rp_*
-- (reports.test.sql) and tests.ob_* (taxes_opening.test.sql); all helper functions are created before any test runs.

-- ------------------------------------------------------------------ I1: who reads the books and the vouchers
create or replace function tests.test_fixwave_01_rls_by_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('fw1@x.test'); c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_box uuid := (r ->> 'box')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_cashier uuid := tests.create_user('fw1c@x.test'); v_store uuid := tests.create_user('fw1s@x.test');
  v_acct uuid := tests.create_user('fw1a@x.test'); v_ext uuid := tests.create_user('fw1e@x.test');
  v_mgr uuid := tests.create_user('fw1m@x.test'); v_mgr2 uuid := tests.create_user('fw1m2@x.test');
  v_b2 uuid; v_box2 uuid; v_cust uuid := tests.party(c, 'customer'); v_doc uuid; v_u uuid;   -- T005-3: a real customer
  n_e int; n_l int; n_v int; n_a int; n_lmain int; n_ca int;
  s_e int; s_l int; s_v int; s_a int; s_ca int;
begin
  perform tests.vc_fake_docs();
  v_b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  select id into v_box2 from public.cash_accounts where company_id = c and branch_id = v_b2;
  perform tests.add_member(c, v_cashier, 'cashier', array['MAIN']);
  perform tests.add_member(c, v_store, 'storekeeper', array['MAIN']);
  perform tests.add_member(c, v_acct, 'accountant');
  perform tests.add_member(c, v_ext, 'external_accountant', array['MAIN']);
  perform tests.add_member(c, v_mgr, 'branch_manager', array['MAIN']);
  perform tests.add_member(c, v_mgr2, 'branch_manager', array['B2']);

  -- the books of MAIN: a manual-style entry, an expense, a settled customer receipt and a transfer MAIN -> B2
  perform tests.set_claims(v_owner);
  perform tests.jv_post(c, jsonb_build_array(tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 100), tests.jv_line(tests.acc_id(c, 'sales'), 'credit', 100)));
  perform tests.vc_post(c, tests.vc_expense(v_box, tests.vc_acc(c, '5222'), 40));
  v_doc := tests.vc_inv(c, v_cust, 'sales', 'SDG', 1, 500);
  perform tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 500, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 500))));
  perform tests.vc_post(c, jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 30));

  select count(*) into n_e from public.journal_entries where company_id = c;
  select count(*) into n_l from public.journal_lines where company_id = c;
  select count(*) into n_lmain from public.journal_lines where company_id = c and branch_id = v_main;
  select count(*) into n_v from public.vouchers where company_id = c;
  select count(*) into n_a from public.voucher_allocations where company_id = c;
  select count(*) into n_ca from public.cash_accounts where company_id = c;
  return next ok(n_e >= 4 and n_v = 3 and n_a = 1 and n_ca = 2, 'precondition: entries, three vouchers, one allocation, two boxes');

  -- cashier and storekeeper of MAIN: nothing of the books, nothing of the vouchers
  foreach v_u in array array[v_cashier, v_store] loop
    perform tests.as_user(v_u);
    select count(*) into s_e from public.journal_entries where company_id = c;
    select count(*) into s_l from public.journal_lines where company_id = c;
    select count(*) into s_v from public.vouchers where company_id = c;
    select count(*) into s_a from public.voucher_allocations where company_id = c;
    perform tests.as_postgres();
    return next is(array[s_e, s_l, s_v, s_a], array[0, 0, 0, 0],
      'a ' || (select role from public.company_members where company_id = c and user_id = v_u)
      || ' of the branch reads no journal entry, line, voucher or allocation');
  end loop;

  -- accountant (every branch): the whole books, every voucher (journal list / journal page / vouchers page)
  perform tests.as_user(v_acct);
  select count(*) into s_e from public.journal_entries where company_id = c;
  select count(*) into s_l from public.journal_lines where company_id = c;
  select count(*) into s_v from public.vouchers where company_id = c;
  select count(*) into s_a from public.voucher_allocations where company_id = c;
  select count(*) into s_ca from public.cash_accounts where company_id = c;
  perform tests.as_postgres();
  return next is(array[s_e, s_l, s_v, s_a, s_ca], array[n_e, n_l, n_v, n_a, n_ca], 'an accountant reads every entry, line, voucher, allocation and box');

  -- external accountant limited to MAIN: MAIN's lines, the MAIN vouchers (all three are on MAIN)
  perform tests.as_user(v_ext);
  select count(*) into s_l from public.journal_lines where company_id = c;
  select count(*) into s_v from public.vouchers where company_id = c;
  select count(*) into s_a from public.voucher_allocations where company_id = c;
  perform tests.as_postgres();
  return next is(array[s_l, s_v, s_a], array[n_lmain, n_v, n_a], 'an external accountant of MAIN reads MAIN''s lines, vouchers and allocations');

  -- branch manager of MAIN (reports.profit.view, cash.expense.post): MAIN's books, the vouchers of MAIN (his expense
  -- screen lists them), the MAIN box for the «دفعت مصروف» picker
  perform tests.as_user(v_mgr);
  select count(*) into s_l from public.journal_lines where company_id = c;
  select count(*) into s_v from public.vouchers where company_id = c and type = 'expense';
  select count(*) into s_ca from public.cash_accounts where company_id = c;
  perform tests.as_postgres();
  return next is(array[s_l, s_v, s_ca], array[n_lmain, 1, 1], 'a branch manager reads his branch''s lines, its expense and its box');

  -- branch manager of B2 only: the transfer whose destination is his box is visible; nothing else of MAIN
  perform tests.as_user(v_mgr2);
  select count(*) into s_v from public.vouchers where company_id = c;
  select count(*) into s_a from public.voucher_allocations where company_id = c;
  select count(*) into s_e from public.journal_entries where company_id = c;
  select count(*) into s_ca from public.cash_accounts where company_id = c;
  perform tests.as_postgres();
  return next is(array[s_v, s_a, s_e, s_ca], array[1, 0, 0, 1],
    'a B2 manager sees the transfer into his box, no MAIN allocation, no MAIN entry header, only his box');
  return next is((select string_agg(policyname, ',' order by policyname collate "C") from pg_policies
                   where schemaname = 'public' and tablename in ('journal_entries', 'journal_lines', 'vouchers', 'voucher_allocations')
                     and qual like '%has_permission%' and qual like '%can_access_branch%'),
    'journal_entries_select,journal_lines_select,voucher_allocations_select,vouchers_select',
    'the four policies combine a permission with the branch scope');
end $$;

-- ------------------------------------------------------------------ I2 / S2: the chart keeps its shape
create or replace function tests.test_fixwave_02_chart_shape()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('fw2@x.test'); c uuid := (r ->> 'company')::uuid;
  v_cash uuid := tests.acc_id(c, 'cash'); v_ib uuid := tests.acc_id(c, 'interbranch');
  v_5 uuid := tests.rp_acc(c, '5'); v_51 uuid := tests.rp_acc(c, '51'); v_522 uuid := tests.rp_acc(c, '522');
  v_11 uuid := tests.rp_acc(c, '11'); v_g uuid; v_leaf uuid;
begin
  -- (a) a child has its parent's type
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('code', '5220', 'name_ar', 'x', 'type', 'asset', 'parent_id', %L))$q$,
      c, v_522)) @> '[{"field":"type","code":"parent_mismatch"}]', 'an asset under expense group 522 => type/parent_mismatch');
  v_leaf := (public.account_upsert(c, jsonb_build_object('code', '5220', 'name_ar', 'مصروف', 'type', 'expense', 'parent_id', v_522)) ->> 'id')::uuid;
  return next ok(v_leaf is not null, 'an expense leaf under 522 is accepted');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'type', 'asset'))$q$, c, v_leaf))
      @> '[{"field":"type","code":"parent_mismatch"}]', 'changing a child''s type away from its parent''s => parent_mismatch');
  v_g := (public.account_upsert(c, '{"code":"6","name_ar":"مجموعة","type":"asset","is_group":true}') ->> 'id')::uuid;
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', %L, 'code', '552'))$q$, c, v_g, tests.rp_acc(c, '55')))
      @> '[{"field":"type","code":"parent_mismatch"}]', 'moving an asset group under an expense group => parent_mismatch');
  perform public.account_upsert(c, jsonb_build_object('code', '61', 'name_ar', 'تحتها', 'type', 'asset', 'parent_id', v_g));
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'type', 'liability'))$q$, c, v_g))
      @> '[{"field":"type","code":"has_children"}]', 'a group with children keeps its type');

  -- (b) a system account keeps its code and parent; its name stays editable
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'code', '1119'))$q$, c, v_cash))
      @> '[{"field":"code","code":"system"}]', 'system account 1111 cannot be re-coded');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', %L, 'code', '1159'))$q$, c, v_cash, tests.rp_acc(c, '115')))
      @> '[{"field":"code","code":"system"}]', 'system account 1111 cannot be re-parented');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'code', '1156'))$q$, c, v_ib))
      @> '[{"field":"code","code":"system"}]', '1155 (interbranch) cannot be re-coded');
  return next lives_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'name_ar', 'الخزينة الكبرى'))$q$, c, v_cash),
    'a system account can still be renamed');
  return next is((select code || ':' || name_ar from public.accounts where id = v_cash), '1111:الخزينة الكبرى', 'renamed, same code');

  -- (c) template groups the code depends on: no re-code, re-parent, type change, leaf switch or deactivation, even when empty
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'code', '6'))$q$, c, v_5))
      @> '[{"field":"code","code":"system"}]', 'group 5 cannot be re-coded');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'type', 'asset'))$q$, c, v_51))
      @> '[{"field":"type","code":"system"}]', 'group 51 keeps its type');
  -- empty template group 541's child out of the way: 5411 is a plain leaf, deactivate it, then try the group
  perform public.account_deactivate(c, tests.rp_acc(c, '5411'));
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'is_group', false))$q$, c, tests.rp_acc(c, '541')))
      @> '[{"field":"is_group","code":"system"}]', 'an emptied template group stays a group');
  return next throws_ok(format($q$select public.account_deactivate(%L, %L)$q$, c, tests.rp_acc(c, '541')), 'P0001', 'IN_USE',
    'an emptied template group cannot be deactivated');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', %L, 'code', '559'))$q$, c, tests.rp_acc(c, '541'), tests.rp_acc(c, '55')))
      @> '[{"field":"code","code":"system"}]', 'an emptied template group cannot be moved');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', null))$q$, c, v_11))
      @> '[{"field":"code","code":"system"}]', 'group 11 cannot leave 1');
  -- a user group is not protected
  return next lives_ok(format($q$select public.account_deactivate(%L, %L)$q$, c, tests.rp_acc(c, '61')), 'a user leaf deactivates');

  -- S2: revenue and expense accounts are SDG only
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('code', '5229', 'name_ar', 'x', 'type', 'expense', 'currency', 'USD', 'parent_id', %L))$q$, c, v_522))
      @> '[{"field":"currency","code":"not_allowed"}]', 'a USD expense account => currency/not_allowed');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('code', '4215', 'name_ar', 'x', 'type', 'revenue', 'currency', 'USD', 'parent_id', %L))$q$, c, tests.rp_acc(c, '421')))
      @> '[{"field":"currency","code":"not_allowed"}]', 'a USD revenue account => currency/not_allowed');
  return next ok(tests.acc_err(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'currency', 'USD'))$q$, c, v_leaf))
      @> '[{"field":"currency","code":"not_allowed"}]', 'an expense account cannot become USD');
  return next lives_ok(format($q$select public.account_upsert(%L, jsonb_build_object('code', '1123', 'name_ar', 'بنك دولار', 'type', 'asset', 'currency', 'USD', 'parent_id', %L))$q$, c, tests.rp_acc(c, '112')),
    'a USD asset account is fine');
end $$;

-- ------------------------------------------------------------------ I3: tax accounts are not control accounts
create or replace function tests.test_fixwave_03_tax_accounts()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('fw3@x.test'); c uuid := (r ->> 'company')::uuid; k text;
begin
  foreach k in array array['interbranch', 'ar', 'employee_advances', 'goods_in_transit', 'inventory'] loop
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_in',%L))$q$, c, tests.acc_id(c, k))))),
      '-:account_in:not_allowed', 'account_in on system account ' || k || ' => not_allowed');
  end loop;
  foreach k in array array['ap', 'salaries_payable'] loop
    return next is(tests.ob_errs(jsonb_build_object('errors', tests.acc_err(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L))$q$, c, tests.acc_id(c, k))))),
      '-:account_out:not_allowed', 'account_out on system account ' || k || ' => not_allowed');
  end loop;
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','x','rate',5,'account_out',%L,'account_in',%L))$q$, c,
      tests.acc_id(c, 'tax_output'), tests.acc_id(c, 'tax_input')), 'the default tax accounts are accepted');
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('name_ar','y','rate',5,'account_out',%L,'account_in',%L))$q$, c,
      tests.rp_acc(c, '2132'), tests.rp_acc(c, '1152')), 'plain leaves of the right type are accepted');
end $$;

-- ------------------------------------------------------------------ I4: a box moves only on its own branch
create or replace function tests.test_fixwave_04_cash_box_branch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('fw4@x.test'); c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_box uuid := (r ->> 'box')::uuid; v_cash uuid := tests.acc_id(c, 'cash'); v_sales uuid := tests.acc_id(c, 'sales');
  v_b2 uuid; v_box2 uuid; v_acc2 uuid; v_id uuid; v_res jsonb; v_e uuid; v_t uuid;
begin
  v_b2 := (public.branch_upsert(c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  select id, account_id into v_box2, v_acc2 from public.cash_accounts where company_id = c and branch_id = v_b2;

  -- the engine
  return next ok(tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, c, jsonb_build_array(
      tests.jv_line(v_cash, 'debit', 5, jsonb_build_object('branch_id', v_b2)), tests.jv_line(v_sales, 'credit', 5))))
    @> '[{"field":"branch_id","code":"cash_box_branch","line":1}]', 'MAIN''s box (1111) on B2 => branch_id/cash_box_branch');
  return next ok(tests.acc_err(format($q$select tests.jv_post(%L, %L)$q$, c, jsonb_build_array(
      tests.jv_line(v_acc2, 'debit', 5), tests.jv_line(v_sales, 'credit', 5))))
    @> '[{"field":"branch_id","code":"cash_box_branch","line":1}]', 'B2''s box on the entry branch MAIN => cash_box_branch');
  return next lives_ok(format($q$select tests.jv_post(%L, %L)$q$, c, jsonb_build_array(
      tests.jv_line(v_acc2, 'debit', 5, jsonb_build_object('branch_id', v_b2)), tests.jv_line(v_sales, 'credit', 5))),
    'B2''s box on B2 is fine (the engine pairs the branches)');
  -- a manual draft is refused at post with the line number
  v_id := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_main, 'entry_date', tests.jv_today(), 'lines', jsonb_build_array(
            tests.jv_line(v_sales, 'debit', 5), tests.jv_line(v_cash, 'credit', 5, jsonb_build_object('branch_id', v_b2))))) ->> 'id')::uuid;
  return next ok(tests.acc_err(format($q$select public.journal_post(%L, %L)$q$, c, v_id))
    @> '[{"field":"branch_id","code":"cash_box_branch","line":2}]', 'journal_post: line 2 => cash_box_branch');

  -- vouchers comply: a transfer and its cancellation post each box on its own branch
  v_t := tests.vc_post(c, jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 70));
  return next is((select count(*)::int from public.journal_lines l join public.cash_accounts b on b.company_id = l.company_id and b.account_id = l.account_id
                   where l.company_id = c and l.branch_id <> b.branch_id), 0, 'after a transfer no box line is on a foreign branch');
  perform public.voucher_cancel(c, v_t, 'خطأ');
  return next is((select count(*)::int from public.journal_lines l join public.cash_accounts b on b.company_id = l.company_id and b.account_id = l.account_id
                   where l.company_id = c and l.branch_id <> b.branch_id), 0, 'nor after its reversal');

  -- opening rows: a box row defaults to the box's branch, another branch is a row error
  v_res := tests.ob_validate(c, jsonb_build_array(tests.ob_row('1113', 'debit', 10, '{"branch":"MAIN"}'), tests.ob_row('3111', 'credit', 10)));
  return next is(tests.ob_errs(v_res), '1:branch:cash_box_branch', 'opening: B2''s box named on MAIN => row error branch/cash_box_branch');
  v_res := tests.ob_apply(c, jsonb_build_array(tests.ob_row('1113', 'debit', 10), tests.ob_row('1111', 'debit', 20), tests.ob_row('3111', 'credit', 30)));
  v_e := (v_res ->> 'entry_id')::uuid;
  return next is((select branch_id from public.journal_lines where entry_id = v_e and account_id = v_acc2), v_b2, 'opening: a box row without branch lands on the box''s branch');
  return next is((select branch_id from public.journal_lines where entry_id = v_e and account_id = v_cash), v_main, 'opening: 1111 lands on MAIN');
  return next is(tests.ib_unbalanced(v_e), 0, 'opening: every branch balances through its own 3214 line');
end $$;

-- ------------------------------------------------------------------ S1: the settlement leaves exactly nothing
create or replace function tests.test_fixwave_05_settlement_residual_and_order()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('fw5@x.test', 2500.5); c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_cust uuid := tests.party(c, 'customer'); v_doc uuid; v_doc2 uuid; v_id uuid; al public.voucher_allocations; v_err jsonb;
begin
  perform tests.vc_fake_docs();
  -- USD 1.25 booked at 2399.995 (2,999.99 SDG), collected in SDG at 2500.5 (3,125.63 SDG):
  -- round(1.25 x (2500.5 - 2399.995)) = 125.63 would leave 0.01 on the customer; the residual 3125.63 - 2999.99 = 125.64 does not
  v_doc := tests.vc_inv(c, v_cust, 'sales', 'USD', 2399.995, 1.25);
  return next is(tests.vc_pbase(c, 'ar', v_cust), 2999.99::numeric, 'the invoice: receivable 2,999.99 SDG');
  v_id := tests.vc_post(c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 3125.63, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 1.25))));
  select * into al from public.voucher_allocations where voucher_id = v_id;
  return next is(al.fx_diff_base, 125.64::numeric, 'fx_diff_base = round(1.25 x 2500.5) - round(1.25 x 2399.995) = 125.64');
  return next is(tests.vc_pbase(c, 'ar', v_cust), 0::numeric, 'the customer clears to exactly 0 SDG');
  return next is(tests.vc_pusd(c, 'ar', v_cust), 0::numeric, 'and to exactly 0 USD');
  return next is(tests.jv_bal(c, tests.acc_id(c, 'fx_gain')), -125.64::numeric, 'the gain is the residual');

  -- documents are taken in (type, id) order; errors keep the input line numbers
  v_doc := tests.vc_doc(c, v_cust, 'SDG', 1, 10);
  v_doc2 := tests.vc_doc(c, v_cust, 'SDG', 1, 10);
  v_id := tests.vc_save(c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'party_id', v_cust, 'amount', 100));
  v_err := tests.acc_err(format($q$select private.allocate_settlement(%L, %L, %L)$q$, c, v_id, jsonb_build_array(
             jsonb_build_object('document_type', 'test_sales_doc', 'document_id', greatest(v_doc, v_doc2), 'amount', 11),
             jsonb_build_object('document_type', 'test_sales_doc', 'document_id', least(v_doc, v_doc2), 'amount', 5),
             jsonb_build_object('document_type', 'aaa_unknown', 'document_id', gen_random_uuid(), 'amount', 1))));
  return next ok(v_err @> '[{"code":"exceeds_open","line":1},{"code":"unknown_document_type","line":3}]'
                 and jsonb_array_length(v_err) = 2, 'errors name the input lines whatever the processing order');
  return next ok((select prosrc from pg_proc where oid = 'private.allocate_settlement(uuid, uuid, jsonb, timestamptz)'::regprocedure)
                   ~ 'with ordinality t\(e, n\)\s+order by', 'allocations are processed in a sorted order');
end $$;

-- ------------------------------------------------------------------ S2: an expense category is never an engine account
create or replace function tests.test_fixwave_06_expense_category()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('fw6@x.test'); c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid; k text; v_id uuid;
begin
  foreach k in array array['fx_loss', 'cogs', 'salaries_expense', 'rounding', 'cash_over_short', 'inventory_loss'] loop
    return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, c, tests.vc_expense(v_box, tests.acc_id(c, k), 10)))
      @> '[{"field":"category_account_id","code":"not_allowed"}]', 'expense on system account ' || k || ' => not_allowed');
  end loop;
  -- a draft that got one anyway (written behind the RPC) is refused at post
  v_id := tests.vc_save(c, tests.vc_expense(v_box, tests.vc_acc(c, '5222'), 10));
  update public.vouchers set counter_account_id = tests.acc_id(c, 'fx_loss') where id = v_id;
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, c, v_id))
    @> '[{"field":"category_account_id","code":"not_allowed"}]', 'voucher_post re-checks the category');
  return next lives_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, c, tests.vc_expense(v_box, tests.vc_acc(c, '5222'), 10)),
    'a plain expense leaf is a category');
end $$;

-- ------------------------------------------------------------------ C1 / I7: branch_upsert
create or replace function tests.test_fixwave_07_branch_upsert_needs_chart()
returns setof text language plpgsql as $$
declare
  v_o uuid := tests.create_user('fw7@x.test'); c uuid := tests.create_company_fixture(v_o);
begin
  perform tests.set_claims(v_o);
  return next ok(tests.acc_err(format($q$select public.branch_upsert(%L, '{"code":"B9","name_ar":"x"}'::jsonb)$q$, c))
    @> '[{"field":"chart","code":"missing_group"}]', 'a company without a chart: branch_upsert fails loudly (chart/missing_group)');
  return next is((select count(*)::int from public.branches where company_id = c and code = 'B9'), 0, 'and creates no branch');
  perform tests.give_chart(c);
  return next lives_ok(format($q$select public.branch_upsert(%L, '{"code":"B9","name_ar":"تسعة"}'::jsonb)$q$, c), 'with a chart it works');
  return next is((select count(*)::int from public.cash_accounts ca join public.branches b on b.id = ca.branch_id
                   where ca.company_id = c and b.code = 'B9' and ca.name = 'خزينة تسعة'), 1, 'and the branch gets its box');
  -- I7: the company row is locked FOR NO KEY UPDATE (FOR UPDATE would block account_upsert's FK key-share and deadlock)
  return next ok((select prosrc from pg_proc where oid = 'public.branch_upsert(uuid, jsonb)'::regprocedure) ~ 'for no key update'
                 and (select prosrc from pg_proc where oid = 'public.branch_upsert(uuid, jsonb)'::regprocedure) !~ 'companies c where c.id = p_company_id for update',
    'branch_upsert locks the company row FOR NO KEY UPDATE');
end $$;
