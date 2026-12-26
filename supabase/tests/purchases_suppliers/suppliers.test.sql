-- T005 Task 3 (migration 20270120000002): suppliers (supplier_upsert / supplier_deactivate / supplier_statement) and the party existence check
-- of vouchers and journal lines (P23).
--   sup_01 isolation: companies (RLS, RPC) and branches (openings, statement), and who reads suppliers at all
--   sup_02 codes: S00001…, a duplicate code (DUPLICATE), field validation
--   sup_03 the currency of a supplier with an entry is fixed (IN_USE {field:'currency', reason:'has_entries'})
--   sup_04 a deactivated supplier (with a balance) is still paid, and takes no new debt (supplier_id/inactive)
--   sup_05 a payment voucher to a random "supplier" (or customer) is refused on save: party_id/not_found
--   sup_06 a manual journal line / an engine line with a random party is refused (the journal_lines trigger)
-- Helpers: sales/invoices.test.sql (tests.sinv_new: owner `user`, branches MAIN `main` and B `b`, USD rate 2650, boxes `box` / `usdbox`,
-- branch manager of B `bm_u`), inventory/transfers.test.sql (tests.tr_k, `mgr_u` an all-branch branch manager, `cash_u` a cashier),
-- inventory/catalog.test.sql (tests.inv_err), accounting/accounts.test.sql (tests.acc_new_company).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- sinv_new + an accountant (all branches) + the opening date (the first day of the current fiscal year) + the company's today
create or replace function tests.sup_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.sinv_new(p_email); c uuid := tests.tr_k(r, 'company'); v_acc uuid; v_tz text;
begin
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.' || p_email);
  perform tests.add_member(c, v_acc, 'accountant', null);
  select timezone into v_tz from public.companies where id = c;
  return r || jsonb_build_object('acc_u', v_acc,
    'od', (select f.start_date from public.fiscal_years f where f.company_id = c and f.start_date <= (now() at time zone v_tz)::date
                                                          and f.end_date >= (now() at time zone v_tz)::date),
    'today', (now() at time zone v_tz)::date);
end $$;

-- calls an RPC as a user and returns {code, detail} of its refusal (null when it succeeds)
create or replace function tests.sup_err(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(p_sql);
end $$;

-- supplier_upsert as a user
create or replace function tests.sup_up(r jsonb, p_user text, p_supplier jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.supplier_upsert(tests.tr_k(r, 'company'), p_supplier);
end $$;

-- a posted payment voucher to a supplier from a box (as a user); returns the voucher id. p_surplus: his yes to a payment above the debt (T014-3)
create or replace function tests.sup_pay(r jsonb, p_user text, p_supplier uuid, p_amount numeric, p_box text default 'box', p_surplus numeric default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := (public.voucher_save_draft(tests.tr_k(r, 'company'), jsonb_build_object('type', 'payment', 'cash_account_id', r ->> p_box,
          'party_type', 'supplier', 'party_id', p_supplier, 'amount', p_amount)) ->> 'id')::uuid;
  if p_surplus is null then
    perform public.voucher_post(tests.tr_k(r, 'company'), v);
  else
    perform tests.vc_post_yes(tests.tr_k(r, 'company'), v, p_surplus);
  end if;
  return v;
end $$;

-- supplier_opening_set as a user, one line per amount, at a branch key
create or replace function tests.sup_open(r jsonb, p_user text, p_supplier uuid, p_amounts numeric[], p_branch text default 'main')
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.supplier_opening_set(tests.tr_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', p_supplier,
           'branch_id', r ->> p_branch, 'lines', (select jsonb_agg(jsonb_build_object('amount', a) order by o) from unnest(p_amounts) with ordinality x(a, o))));
end $$;

-- rows a user reads from a table of the company (under RLS)
create or replace function tests.sup_count(r jsonb, p_user text, p_table text)
returns int language plpgsql as $$
declare n int;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  execute format('select count(*)::int from public.%I where company_id = %L', p_table, tests.tr_k(r, 'company')) into n;
  perform tests.as_postgres();
  return n;
end $$;

-- ------------------------------------------------------------------ sup_01 isolation
create or replace function tests.test_sup_01_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sup01@x.test'); c uuid := tests.tr_k(r, 'company');
  o jsonb := tests.acc_new_company('sup01o@x.test'); oc uuid := (o ->> 'company')::uuid; ou uuid := (o ->> 'user')::uuid;
  s uuid; so uuid; e jsonb; st jsonb;
begin
  s := (tests.sup_up(r, 'user', '{"name":"مورد الشمال","phone":"0912000100"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_user(ou);
  so := (public.supplier_upsert(oc, '{"name":"مورد شركة أخرى"}'::jsonb) ->> 'id')::uuid;
  -- companies
  return next is((select count(*)::int from public.suppliers where id = s), 0, 'the owner of another company does not read our supplier');
  return next is((select count(*)::int from public.suppliers where id = so), 1, '... and reads his own');
  return next is(tests.inv_err(format($q$select public.supplier_upsert(%L, %L)$q$, oc, jsonb_build_object('id', s, 'name', 'x'))) ->> 'code', 'NOT_FOUND',
                 'he cannot change our supplier through his company');
  return next is(tests.inv_err(format($q$select public.supplier_upsert(%L, '{"name":"x"}')$q$, c)) ->> 'code', 'NOT_A_MEMBER',
                 '... nor write into our company');
  return next is(tests.inv_err(format($q$select public.supplier_statement(%L, %L)$q$, oc, s)) ->> 'code', 'NOT_FOUND',
                 '... nor read our supplier''s statement through his company');
  -- who reads suppliers: any purchases.* right
  return next is(tests.sup_count(r, 'user', 'suppliers'), 1, 'the owner reads the supplier');
  return next is(tests.sup_count(r, 'bm_u', 'suppliers'), 1, 'a branch manager (purchases.invoice.post) reads it');
  return next is(tests.sup_count(r, 'cash_u', 'suppliers'), 0, 'a cashier (no purchases right) reads none');
  return next is(tests.sup_count(r, 'km_u', 'suppliers'), 0, 'a storekeeper reads none');
  e := tests.sup_err(r, 'bm_u', format($q$select public.supplier_upsert(%L, '{"name":"x"}')$q$, c));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.suppliers.manage',
                 'a branch manager does not manage suppliers');
  -- branches: an opening in B is read by B's manager only among the branch-limited; the statement is scoped
  perform tests.sup_open(r, 'acc_u', s, array[700]::numeric[], 'b');
  return next is(tests.sup_count(r, 'bm_u', 'supplier_openings') || '/' || tests.sup_count(r, 'bm_u', 'supplier_opening_lines'), '1/1',
                 'the manager of B reads the opening of B and its line');
  perform tests.as_postgres();
  update public.member_branches set branch_id = tests.tr_k(r, 'main')
   where company_id = c and member_id = tests.tr_k(r, 'bm_m');
  return next is(tests.sup_count(r, 'bm_u', 'supplier_openings') || '/' || tests.sup_count(r, 'bm_u', 'supplier_opening_lines'), '0/0',
                 'moved to MAIN, he reads neither');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  st := public.supplier_statement(c, s);
  return next is((st ->> 'branch_scoped') || ':' || jsonb_array_length(st -> 'rows') || ':' || trim_scale((st ->> 'closing_balance')::numeric),
                 'true:0:0', 'his statement is branch-scoped: no line of B');
  return next is(tests.sup_count(r, 'cash_u', 'supplier_openings'), 0, 'a cashier reads no opening');
  return next is(tests.sup_count(r, 'acc_u', 'supplier_openings'), 1, 'the accountant (accounting.opening) reads it');
  perform tests.as_user(tests.tr_k(r, 'user'));
  st := public.supplier_statement(c, s);
  return next is((st ->> 'branch_scoped') || ':' || jsonb_array_length(st -> 'rows') || ':' || trim_scale((st ->> 'closing_balance')::numeric),
                 'false:1:700', 'the owner''s statement shows the 700 owed');
  -- the statement is a cost read (owner rule q8)
  e := tests.sup_err(r, 'cash_u', format($q$select public.supplier_statement(%L, %L)$q$, c, s));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view', 'a cashier reads no statement');
  return next is(tests.sup_count(r, 'mgr_u', 'supplier_openings'), 1, 'an all-branch manager (purchases right + cost view) reads the opening');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  e := tests.sup_err(r, 'mgr_u', format($q$select public.supplier_statement(%L, %L)$q$, c, s));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view',
                 'a branch manager whose cost view was withdrawn reads no statement');
  return next is(tests.sup_count(r, 'mgr_u', 'supplier_openings') || '/' || tests.sup_count(r, 'mgr_u', 'supplier_opening_lines'), '0/0',
                 '... nor the openings (amounts owed for purchases are cost: owner q8)');
  return next is(tests.sup_count(r, 'mgr_u', 'suppliers'), 1, '... the supplier itself stays readable');
end $$;

-- ------------------------------------------------------------------ sup_02 codes and validation
create or replace function tests.test_sup_02_codes_duplicate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sup02@x.test'); c uuid := tests.tr_k(r, 'company'); a jsonb; b jsonb; e jsonb;
begin
  a := tests.sup_up(r, 'acc_u', '{"name":"مورد أ","currency":"USD","payment_terms_days":45,"address":"السوق العربي","notes":"جملة"}'::jsonb);
  b := tests.sup_up(r, 'acc_u', '{"name":"مورد ب"}'::jsonb);
  return next is((a ->> 'code') || ',' || (b ->> 'code') || ',' || (a ->> 'created'), 'S00001,S00002,true', 'codes S00001, S00002 by default');
  perform tests.as_postgres();
  return next is((select currency || ':' || payment_terms_days || ':' || address || ':' || is_active from public.suppliers where id = (a ->> 'id')::uuid),
                 'USD:45:السوق العربي:true', 'currency, terms and address are kept');
  return next is((select count(*)::int from audit.log where company_id = c and table_name = 'suppliers' and action = 'insert'), 2,
                 'each new supplier is audited');
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, '{"name":"مورد ج","code":"s00001"}')$q$, c));
  return next is(e, '{"code":"DUPLICATE","detail":{"field":"code"}}'::jsonb, 'a code already used (any case): DUPLICATE {field:code}');
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, %L)$q$, c, jsonb_build_object('id', b ->> 'id', 'code', 'S00001')));
  return next is(e ->> 'code', 'DUPLICATE', '... on an update too');
  b := tests.sup_up(r, 'acc_u', jsonb_build_object('id', b ->> 'id', 'code', 'SUP-B', 'phone', '+249 912 000 200'));
  return next is((b ->> 'code') || ':' || (b ->> 'created'), 'SUP-B:false', 'a free code is taken on an update');
  a := tests.sup_up(r, 'acc_u', '{"name":"مورد د"}'::jsonb);
  return next is(a ->> 'code', 'S00002', 'the next default code fills from the highest S number');
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, '{"name":" ","phone":"abc","currency":"EUR","payment_terms_days":4000,"color":"red"}')$q$, c));
  return next is((select string_agg((x ->> 'field') || '/' || (x ->> 'code'), ' ' order by (x ->> 'field') collate "C") from jsonb_array_elements(e -> 'detail' -> 'errors') x),
                 'color/unknown currency/invalid name/invalid payment_terms_days/invalid phone/invalid', 'every wrong field is named');
end $$;

-- ------------------------------------------------------------------ sup_03 the currency is fixed once the supplier has an entry
create or replace function tests.test_sup_03_currency_in_use()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sup03@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; e jsonb;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد العملة"}'::jsonb) ->> 'id')::uuid;
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'currency', 'USD'));
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'currency', 'SDG'));
  perform tests.as_postgres();
  return next is((select currency from public.suppliers where id = s), 'SDG', 'without an entry the currency may change');
  perform tests.sup_pay(r, 'user', s, 1500, p_surplus => 1500);   -- nothing is owed
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_upsert(%L, %L)$q$, c, jsonb_build_object('id', s, 'currency', 'USD')));
  return next is(e, '{"code":"IN_USE","detail":{"field":"currency","reason":"has_entries"}}'::jsonb,
                 'after a payment the currency is fixed: IN_USE {currency, has_entries}');
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'name', 'مورد العملة المعدل', 'currency', 'SDG'));
  perform tests.as_postgres();
  return next is((select name || ':' || currency from public.suppliers where id = s), 'مورد العملة المعدل:SDG', 'other fields still change');
end $$;

-- ------------------------------------------------------------------ sup_04 a deactivated supplier is paid, and takes no new debt
create or replace function tests.test_sup_04_inactive_paid_not_invoiced()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sup04@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; o jsonb; d jsonb; v uuid; e jsonb;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد موقوف"}'::jsonb) ->> 'id')::uuid;
  o := tests.sup_open(r, 'acc_u', s, array[2000]::numeric[]);
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  d := public.supplier_deactivate(c, s);
  return next is(d ->> 'is_active', 'false', 'a supplier with a balance of 2,000 is deactivated');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'supplier_deactivate' and record_id = s), 1, 'audited once');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  perform public.supplier_deactivate(c, s);
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'supplier_deactivate' and record_id = s), 1,
                 'deactivating again changes nothing');
  -- still paid
  v := tests.sup_pay(r, 'user', s, 800);
  perform tests.as_postgres();
  return next is((select status from public.vouchers where id = v), 'posted', 'a payment to the inactive supplier posts');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((public.supplier_statement(c, s) ->> 'closing_balance')::numeric, 1200::numeric, 'he is owed 1,200');
  -- no new debt: a new opening is refused (the purchase invoice and order refuse him from Tasks 3b / 4 with the same code)
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_opening_set(%L, %L)$q$, c,
         jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main', 'lines', '[{"amount": 5}]'::jsonb)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"supplier_id","code":"inactive"}]'::jsonb, 'a new debt to an inactive supplier: supplier_id/inactive');
  perform tests.sup_up(r, 'acc_u', jsonb_build_object('id', s, 'is_active', true));
  perform tests.as_postgres();
  return next is((select is_active from public.suppliers where id = s), true, 'supplier_upsert {is_active:true} reactivates');
  e := tests.sup_err(r, 'acc_u', format($q$select public.supplier_deactivate(%L, %L)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown supplier: NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ sup_05 a voucher to a party that does not exist
create or replace function tests.test_sup_05_voucher_random_party()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sup05@x.test'); c uuid := tests.tr_k(r, 'company');
  o jsonb := tests.acc_new_company('sup05o@x.test'); s uuid; so uuid; e jsonb; n0 int; v uuid;
begin
  perform tests.as_user((o ->> 'user')::uuid);
  so := (public.supplier_upsert((o ->> 'company')::uuid, '{"name":"مورد غريب"}'::jsonb) ->> 'id')::uuid;
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد حقيقي"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  n0 := (select count(*)::int from public.vouchers where company_id = c);
  e := tests.sup_err(r, 'user', format($q$select public.voucher_save_draft(%L, %L)$q$, c, jsonb_build_object('type', 'payment',
         'cash_account_id', r ->> 'box', 'party_type', 'supplier', 'party_id', gen_random_uuid(), 'amount', 100)));
  return next is(e, '{"code":"VALIDATION_FAILED","detail":{"errors":[{"field":"party_id","code":"not_found"}]}}'::jsonb,
                 'a payment to a random supplier id: party_id/not_found');
  e := tests.sup_err(r, 'user', format($q$select public.voucher_save_draft(%L, %L)$q$, c, jsonb_build_object('type', 'payment',
         'cash_account_id', r ->> 'box', 'party_type', 'supplier', 'party_id', so, 'amount', 100, 'request_id', gen_random_uuid())));
  return next is(e -> 'detail' -> 'errors', '[{"field":"party_id","code":"not_found"}]'::jsonb, '... the supplier of another company too');
  e := tests.sup_err(r, 'user', format($q$select public.voucher_save_draft(%L, %L)$q$, c, jsonb_build_object('type', 'receipt',
         'cash_account_id', r ->> 'box', 'party_type', 'customer', 'party_id', gen_random_uuid(), 'amount', 100)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"party_id","code":"not_found"}]'::jsonb, '... and a receipt from a random customer id');
  e := tests.sup_err(r, 'user', format($q$select public.voucher_save_draft(%L, %L)$q$, c, jsonb_build_object('type', 'payment',
         'cash_account_id', r ->> 'box', 'party_type', 'customer', 'party_id', s, 'amount', 100)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"party_id","code":"not_found"}]'::jsonb, '... and a supplier given as a customer');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.vouchers where company_id = c), n0, 'nothing was saved');
  v := tests.sup_pay(r, 'user', s, 100, p_surplus => 100);   -- nothing is owed
  perform tests.as_postgres();
  return next is((select a.code || ':' || l.party_type || ':' || (l.party_id = s) from public.vouchers x
                    join public.journal_lines l on l.entry_id = x.journal_entry_id and l.debit > 0
                    join public.accounts a on a.id = l.account_id where x.id = v), '2111:supplier:true',
                 'a payment to a real supplier posts Dr 2111 with the party (a payment without an invoice, on account: owner q1)');
  -- a draft saved before the check (written straight into the table) is refused when posted, by the journal_lines trigger
  insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                               amount, created_by)
  select gen_random_uuid(), c, branch_id, 'payment', 'draft', (r ->> 'today')::date, id, 'supplier', gen_random_uuid(), 'SDG', 1, 50, tests.tr_k(r, 'user')
    from public.cash_accounts where id = tests.tr_k(r, 'box')
  returning id into v;
  e := tests.sup_err(r, 'user', format($q$select public.voucher_post(%L, %L)$q$, c, v));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'party_id', 'an old draft with a random supplier is refused at posting (party_id)');
end $$;

-- ------------------------------------------------------------------ sup_06 journal lines with a party that does not exist
create or replace function tests.test_sup_06_journal_random_party()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sup_new('sup06@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid; v_2112 uuid; v_cash uuid; d uuid; e jsonb; n0 int;
  v_e uuid;
begin
  s := (tests.sup_up(r, 'acc_u', '{"name":"مورد القيد"}'::jsonb) ->> 'id')::uuid;
  perform tests.as_postgres();
  select id into v_2112 from public.accounts where company_id = c and code = '2112';
  v_cash := private.mapped_account(c, tests.tr_k(r, 'main'), 'cash');
  n0 := (select count(*)::int from public.journal_lines where company_id = c);
  -- a manual journal: refused at SAVE with the index of its line (fix round 1, I2)
  e := tests.sup_err(r, 'acc_u', format($q$select public.journal_save_draft(%L, %L)$q$, c, jsonb_build_object('branch_id', r ->> 'main',
         'entry_date', (r ->> 'today'), 'description', 'قيد يدوي',
         'lines', jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', 10),
                                    jsonb_build_object('account_id', v_2112, 'credit', 10, 'party_type', 'supplier', 'party_id', gen_random_uuid())))));
  return next is(e, '{"code":"VALIDATION_FAILED","detail":{"errors":[{"field":"party_id","code":"not_found","line":2}]}}'::jsonb,
                 'a manual journal line with a random supplier is refused when saved: party_id/not_found on its line');
  e := tests.sup_err(r, 'acc_u', format($q$select public.journal_save_draft(%L, %L)$q$, c, jsonb_build_object('branch_id', r ->> 'main',
         'entry_date', (r ->> 'today'), 'description', 'قيد يدوي',
         'lines', jsonb_build_array(jsonb_build_object('account_id', v_2112, 'credit', 10, 'party_type', 'customer', 'party_id', s),
                                    jsonb_build_object('account_id', v_cash, 'debit', 10)))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"party_id","code":"not_found","line":1}]'::jsonb, '... a supplier named as a customer too');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  d := (public.journal_save_draft(c, jsonb_build_object('branch_id', r ->> 'main', 'entry_date', (r ->> 'today'), 'description', 'قيد يدوي',
          'lines', jsonb_build_array(jsonb_build_object('account_id', v_cash, 'debit', 10),
                                     jsonb_build_object('account_id', v_2112, 'credit', 10, 'party_type', 'supplier', 'party_id', s)))) ->> 'id')::uuid;
  return next ok(d is not null, 'with a real supplier the draft is saved');
  -- a draft that holds a random party (saved before this check: written straight into the row) is refused at posting by the trigger
  perform tests.as_postgres();
  update public.journal_entries set draft_lines = jsonb_set(draft_lines, '{1,party_id}', to_jsonb(gen_random_uuid()::text)) where id = d;
  e := tests.sup_err(r, 'acc_u', format($q$select public.journal_post(%L, %L)$q$, c, d));
  return next is(e, '{"code":"VALIDATION_FAILED","detail":{"errors":[{"field":"party_id","code":"not_found","line":2}]}}'::jsonb,
                 'an old draft with a random supplier is refused when posted: party_id/not_found on its line');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_lines where company_id = c), n0, 'no line was written');
  -- the engine (every document) is checked as well
  e := tests.inv_err(format($q$select private.post_journal(%L, %L, %L, 'test', gen_random_uuid(), 'x', %L)$q$, c, r ->> 'main', r ->> 'today',
         jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', 10),
                           jsonb_build_object('account_key', 'ap', 'credit', 10, 'party_type', 'supplier', 'party_id', gen_random_uuid()))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'party_id', 'an engine line on 2111 with a random supplier is refused');
  e := tests.inv_err(format($q$select private.post_journal(%L, %L, %L, 'test', gen_random_uuid(), 'x', %L)$q$, c, r ->> 'main', r ->> 'today',
         jsonb_build_array(jsonb_build_object('account_key', 'ar', 'debit', 10, 'party_type', 'customer', 'party_id', s),
                           jsonb_build_object('account_key', 'sales', 'credit', 10))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'field', 'party_id', '... and a customer line naming a supplier id');
  -- a real supplier passes
  v_e := private.post_journal(c, tests.tr_k(r, 'main'), (r ->> 'today')::date, 'test', gen_random_uuid(), 'x',
           jsonb_build_array(jsonb_build_object('account_key', 'inventory', 'debit', 10),
                             jsonb_build_object('account_key', 'ap', 'credit', 10, 'party_type', 'supplier', 'party_id', s)));
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e and party_id = s), 1, 'a line of a real supplier posts');
end $$;
