-- T013 PR 4b: who may, what he sees, the log.
--   exw_01 rights and branches      exw_02 the storekeeper and the cashier      exw_03 a payer who does not buy      exw_04 the log      exw_05 a subscription that ended      exw_06 a member of one branch
create or replace function tests.test_exw_01_rights()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.exp_boxb(tests.dst_co('exw01@x.test')), 'acc', 'accountant'), 'accb', 'accountant', 'b'); o jsonb := tests.dst_co('exw01o@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's2'); b jsonb; f text; q jsonb; k text; bill jsonb; paid jsonb;
begin
  b := tests.exp_new(r, '5123', 10, tests.exp_to(r, s)); bill := tests.exp_pl(r, '5123', 10, tests.exp_to(r, s)); paid := tests.exp_pl(r, '5123', 10, tests.exp_box(r, 'usdbox')); f := tests.exp_print(r);
  foreach q in array array[bill, paid] loop k := q #>> '{payee,type}';
    return next is((tests.exp_err(r, q, 'km_u') ->> 'code', tests.exp_err(r, q, 'cash_u') ->> 'code', tests.exp_err(r || jsonb_build_object('z', o -> 'user'), q, 'z') ->> 'code', tests.exp_err(r, q, 'accb') ->> 'code'), ('INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text, 'NOT_A_MEMBER'::text, 'BRANCH_OUT_OF_SCOPE'::text), k || ': the storekeeper, the cashier, a stranger, another branch');
    return next is(tests.exp_err(r, q || '{"exchange_rate": 2000}', 'mgr_u') #>> '{detail,permission}', 'purchases.rate.override', k || ': a manager does not type a rate');
  end loop;
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'cash.expense.post', false);
  return next is((tests.exp_err(r, paid, 'acc') #>> '{detail,permission}', tests.exp_err(r, bill || jsonb_build_object('request_id', gen_random_uuid()), 'acc')), ('cash.expense.post'::text, null::jsonb), 'who pays no expense from a box records the bill alone');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  return next is((tests.exp_err(r, bill, 'mgr_u') #>> '{detail,permission}', tests.exp_cerr(r, tests.exp_id(b), 'mgr_u') #>> '{detail,permission}'), ('inventory.cost.view'::text, 'inventory.cost.view'::text), 'who does not see costs does neither');
  return next is((has_function_privilege('anon', 'public.import_expense_post(uuid, jsonb)', 'execute'), has_function_privilege('anon', 'public.import_expense_cancel(uuid, uuid, text, uuid)', 'execute'), has_table_privilege('anon', 'public.purchase_expenses', 'select'), has_table_privilege('authenticated', 'public.purchase_expenses', 'insert, update, delete'),
    (select relrowsecurity and relforcerowsecurity from pg_class where oid = 'public.purchase_expenses'::regclass)), (false, false, false, false, true), 'nothing without a session, no write but by the functions, rows protected and forced');
  perform tests.as_user(tests.tr_k(o, 'user')); return next is((select count(*)::int from public.purchase_expenses where company_id = c), 0, 'another company''s owner reads none'); perform tests.as_postgres();
end $$;

create or replace function tests.test_exw_02_the_storekeeper()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('exw02@x.test'), 'cv', 'accountant'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.exp_sup(r, 'وكيل'); b jsonb; u text; o text; w text; t record; n int; pic text := c || '/x/bill.jpg';
begin
  b := tests.exp_new(r, '5123', 7919.57, tests.exp_to(r, s), jsonb_build_object('tax_amount', 1346.33, 'description', 'سر الفاتورة', 'reference', 'REF-SECRET', 'attachment_path', pic)); perform tests.exp_new(r, '5122', 6841.13, tests.exp_box(r, 'box'), '{"description": "سر المدفوع"}');
  insert into storage.objects (bucket_id, name) values ('payment-attachments', pic);
  foreach u in array array['km_u', 'cash_u'] loop o := '';
    perform tests.as_user(tests.tr_k(r, u));
    for t in select tablename from pg_tables where schemaname = 'public' order by 1 loop begin execute format('select coalesce(string_agg(x::text, '' ''), '''') from public.%I x', t.tablename) into w; o := o || w; exception when insufficient_privilege then null; end; end loop;
    select count(*) into n from storage.objects where name = pic; perform tests.as_postgres(); w := tests.leak_text(o);
    return next ok(length(w) > 500, u || ' reads his own');
    return next is(((select string_agg(p, ', ') from unnest(case u when 'km_u' then array['7919', '1346', '9265.9', '6841', 'IEX-', 'سر ', 'REF-SECRET', b #>> '{document,id}'] else array['7919', '1346', '9265.9', 'IEX-', 'سر الفاتورة', 'REF-SECRET', b #>> '{document,id}'] end) p where strpos(case when p = b #>> '{document,id}' then o else w end, p) > 0), n), (null::text, 0), u || ': no amount, number, word or picture of a bill');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'cv')); return next is(((select number from public.purchase_expenses), (select count(*)::int from storage.objects where name = pic)), (b #>> '{document,number}', 1), 'who reads purchases reads the bill and its picture'); perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'inventory.cost.view', false);
  perform tests.as_user(tests.tr_k(r, 'cv')); return next is(((select count(*)::int from public.purchase_expenses), (select count(*)::int from storage.objects where name = pic)), (0, 0), '... and not without the cost view'); perform tests.as_postgres();
end $$;

-- the rule of purchase invoices: a payer who neither buys nor orders reads no bill. The age report, by which his form is filled, gives him its number and his, as an invoice's
create or replace function tests.test_exw_03_a_payer_who_does_not_buy()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('exw03@x.test'), 'acc', 'accountant'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.exp_sup(r, 'وكيل'); b jsonb; i uuid; a jsonb; p jsonb;
begin
  i := tests.exp_inv(r, s, 1000, 5, '{"supplier_invoice_no": "S-1"}'); b := tests.exp_new(r, '5123', 100, tests.exp_to(r, s), '{"reference": "S-2"}'); perform tests.exp_opening(r, s, 30);
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'purchases.invoice.post', false), (c, 'accountant', 'purchases.order.create', false);
  perform tests.as_user(tests.tr_k(r, 'acc')); return next is(((select count(*)::int from public.purchase_invoices), (select count(*)::int from public.purchase_expenses)), (0, 0), 'he reads neither invoices nor bills'); perform tests.as_postgres();
  a := tests.exp_age(r, s, 'acc');
  return next is((select jsonb_agg(jsonb_build_array(x ->> 'source_type', x ->> 'number', x ->> 'supplier_invoice_no') order by x ->> 'source_type') from jsonb_array_elements(a -> 'items') x),
    jsonb_build_array(jsonb_build_array('purchase_expense', b #>> '{document,number}', 'S-2'), jsonb_build_array('purchase_invoice', (select number from public.purchase_invoices where id = i), 'S-1'), jsonb_build_array('supplier_opening', null, null)), 'his form names each debt; an opening has no number');
  p := tests.exp_pay(r, s, 1130, 'box', null, '{}', 'acc');
  return next is(tests.exp_named(p), (select number from public.purchase_invoices where id = i) || ':1000 ' || (b #>> '{document,number}') || ':100 on account:30', 'he pays, and the answer names them');
end $$;

create or replace function tests.test_exw_04_the_log()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exw04@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); s uuid := tests.exp_sup(r, 'وكيل', 'SDG', 10); b jsonb; x jsonb; rd uuid; own text; his text; w text; p text; n text;
begin
  b := tests.exp_new(r, '5123', 7919.5, tests.exp_to(r, s), '{"tax_amount": 1346.25}'); n := b #>> '{document,number}'; perform tests.rca_cut(c, 30); x := tests.exp_cancel(r, tests.exp_id(b), 'user', 'سبب الإلغاء'); perform tests.rca_cut(c, 10);
  return next is((select new_data from audit.log where company_id = c and action = 'import_expense_post' and table_name = 'purchase_expenses' and document_number = n), jsonb_build_object('supplier_id', s, 'supplier', 'وكيل', 'account', '5123', 'date', tests.dd_today(), 'currency', 'SDG', 'amount', 7919.50, 'tax', 1346.25,
    'exchange_rate', 1.00000000, 'amount_base', 7919.50, 'tax_base', 1346.25, 'due_date', tests.dd_today() + 10, 'entry_id', b -> 'entry_id'), 'the event of the post');
  return next is((select new_data from audit.log where company_id = c and action = 'import_expense_cancel' and table_name = 'purchase_expenses' and document_number = n), jsonb_build_object('reason', 'سبب الإلغاء', 'date', tests.dd_today(), 'amount_base', 7919.50, 'tax_base', 1346.25, 'reversal_entry_id', x -> 'reversal_entry_id'), 'of the cancel');
  b := tests.exp_new(r, '5122', 12, tests.exp_box(r, 'box')); return next is((select string_agg(action, ',') from audit.log where company_id = c and record_id = tests.exp_id(b) and action not in ('insert', 'update')), 'post', 'an expense paid: the voucher''s own event alone'); perform tests.rca_cut(c, 5);
  rd := tests.aud_reader(c, 'exw04r@x.test', array['inventory.cost.view']);
  foreach w in array array['operations', 'details'] loop
    select tests.leak_text(string_agg(y::text, ' ')) into own from tests.aud_walk(o, c, case w when 'operations' then '{"view": "operations"}'::jsonb else '{}' end) y; select tests.leak_text(string_agg(y::text, ' ')) into his from tests.aud_walk(rd, c, case w when 'operations' then '{"view": "operations"}'::jsonb else '{}' end) y;
    foreach p in array array[n, '7919.5', '1346.25', 'سبب الإلغاء'] loop return next is((strpos(own, p) > 0, strpos(coalesce(his, ''), p)), (true, 0), w || ', ' || p || ': the owner finds it, who does not see costs does not'); end loop;
  end loop;
  return next is(((select count(*)::int from tests.aud_walk(o, c, '{"view": "operations", "number": "IEX-"}')), (select count(*)::int from tests.aud_walk(rd, c, '{"view": "operations", "number": "IEX-"}'))), (2, 0), 'by its number: two operations, and none');
end $$;

create or replace function tests.test_exw_05_read_only()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exw05@x.test'); b jsonb := tests.exp_new(r, '5123', 10, tests.exp_to(r, tests.tr_k(r, 's1')));
begin
  update public.companies set status = 'read_only' where id = tests.tr_k(r, 'company');
  return next is((tests.exp_err(r, tests.exp_pl(r, '5123', 10, tests.exp_to(r, tests.tr_k(r, 's1')))) ->> 'code', tests.exp_err(r, tests.exp_pl(r, '5123', 10, tests.exp_box(r, 'box'))) ->> 'code', tests.exp_cerr(r, tests.exp_id(b)) ->> 'code'), ('SUBSCRIPTION_READ_ONLY'::text, 'SUBSCRIPTION_READ_ONLY'::text, 'SUBSCRIPTION_READ_ONLY'::text), 'nothing is written after the subscription ended');
end $$;

-- the bill's page is one record: it is not narrowed by the shell's branch, so these rows alone decide who finds it
create or replace function tests.test_exw_06_a_member_of_one_branch()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.exp_who(tests.exp_boxb(tests.dst_co('exw06@x.test')), 'acc', 'accountant'), 'accb', 'accountant', 'b'); s uuid := tests.exp_sup(r, 'وكيل'); a jsonb; b jsonb; u text; n text; o text := '';
begin
  a := tests.exp_new(r, '5123', 300, tests.exp_to(r, s)); b := tests.exp_new(r, '5123', 40, jsonb_build_object('type', 'supplier', 'supplier_id', s, 'branch_id', r ->> 'b'));
  foreach u in array array['user', 'acc', 'accb'] loop
    perform tests.as_user(tests.tr_k(r, u)); select string_agg(case id when tests.exp_id(a) then 'main' when tests.exp_id(b) then 'b' end, '+' order by amount desc) into n from public.purchase_expenses; perform tests.as_postgres(); o := o || u || ':' || coalesce(n, 'none') || ' ';
  end loop;
  return next is(o, 'user:main+b acc:main+b accb:b ', 'who reaches both branches reads both bills, a member of one branch that branch''s alone');
end $$;
