-- T013 PR 4a: who may, what he sees, the log, the report.
--   dsw_01 rights and branches of every call      dsw_02 the storekeeper      dsw_03 what is hidden of another branch      dsw_04 the log      dsw_07 a subscription that ended      dsw_09 the cost view alone      dsw_10 what a search for a figure leaves out      (dsw_05, 06, 08: t13_distribution_days)
-- a member: its user under the key p_k
create or replace function tests.dsw_add(r jsonb, p_k text, p_role text, p_branch text default null) returns jsonb language plpgsql as $$
declare u uuid; begin perform tests.as_postgres(); u := tests.create_user(p_k || '.' || (r ->> 'company') || '@x.test');
  perform tests.add_member(tests.tr_k(r, 'company'), u, p_role, case when p_branch is not null then array[(select code from public.branches where id = tests.tr_k(r, p_branch))] end); return r || jsonb_build_object(p_k, u); end $$;
create or replace function tests.dsw_all(r jsonb, p_inv uuid, p_dist uuid, p_entry uuid, p_exp uuid) returns table (what text, sql text) language sql as $$ values
  ('post', format('select public.expense_distribution_post(%L, %L::jsonb)', r ->> 'company', tests.dst_pl(p_inv, jsonb_build_array(jsonb_build_array(p_exp, 1, 'value'))))), ('cancel', format('select public.expense_distribution_cancel(%L, %L, ''x'', gen_random_uuid())', r ->> 'company', p_dist)),
  ('read', format('select public.expense_distributions_read(%L, %L::jsonb)', r ->> 'company', jsonb_build_object('invoice_id', p_inv))), ('read one', format('select public.expense_distributions_read(%L, %L::jsonb)', r ->> 'company', jsonb_build_object('distribution_id', p_dist))),
  ('read by entry', format('select public.expense_distributions_read(%L, %L::jsonb)', r ->> 'company', jsonb_build_object('entry_id', p_entry))), ('report', format('select public.report_unallocated_import_expenses(%L)', r ->> 'company')) $$;
create or replace function tests.test_dsw_01_rights()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw01@x.test'); o jsonb := tests.dst_co('dsw01o@x.test'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 100); d uuid := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 40, 'value'))); en uuid; f text; q record; c uuid := tests.tr_k(r, 'company');
begin
  select entry_id into en from public.journal_lines where id = e;
  r := tests.dsw_add(tests.dsw_add(tests.dsw_add(r, 'acc', 'accountant'), 'accb', 'accountant', 'b'), 'cashier', 'cashier');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  f := tests.dst_print(r);
  for q in select * from tests.dsw_all(r, v, d, en, e) loop
    return next is((tests.dst_call(r, 'km_u', q.sql) ->> 'code', tests.dst_call(r, 'cashier', q.sql) ->> 'code', tests.dst_call(r, 'mgr_u', q.sql) ->> 'code', tests.dst_call(r || jsonb_build_object('z', o -> 'user'), 'z', q.sql) ->> 'code'),
      ('INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text, 'INSUFFICIENT_PERMISSION'::text, 'NOT_A_MEMBER'::text), q.what || ': the storekeeper, the cashier, a manager who does not see costs, a stranger');
    return next is(coalesce(tests.dst_call(r, 'accb', q.sql) ->> 'code', 'may'), case q.what when 'report' then 'may' when 'read by entry' then 'NOT_FOUND' else 'BRANCH_OUT_OF_SCOPE' end, q.what || ': the accountant of another branch');
  end loop;
  for q in select * from tests.dsw_all(r || jsonb_build_object('company', o -> 'company'), v, d, en, e) where what <> 'report' loop
    return next is(tests.dst_call(o, 'user', q.sql) ->> 'code', 'NOT_FOUND', q.what || ': another company''s owner, in his own');
  end loop;
  for q in select * from tests.dsw_all(r, v, d, en, e) loop
    return next is(has_function_privilege('anon', split_part(split_part(q.sql, 'select ', 2), '(', 1)::regproc::oid, 'execute'), false, q.what || ': never without a session');
  end loop;
  return next is(tests.dst_print(r), f, 'nothing written');
  return next is((select string_agg(x::text, ' ') from unnest(array['expense_distributions', 'expense_distribution_sources', 'expense_distribution_shares']) t(x) where has_table_privilege('authenticated', 'private.' || t.x, 'select') or has_table_privilege('anon', 'private.' || t.x, 'select')), null, 'the tables are read by nobody');
  for q in select * from tests.dsw_all(r, v, d, en, e) where what not in ('cancel') union all select 'cancel', sql from tests.dsw_all(r, v, d, en, e) where what = 'cancel' loop
    return next is(tests.dst_call(r, 'acc', q.sql), null, q.what || ': the accountant may');
  end loop;
  return next is(tests.lat_errs(tests.dst_call(r, 'user', format('select public.expense_distributions_read(%L, %L::jsonb)', c, jsonb_build_object('invoice_id', v, 'entry_id', en)))), 'VALIDATION_FAILED filters/invalid', 'one thing at a time');
end $$;

create or replace function tests.test_dsw_02_the_storekeeper()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw02@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid := tests.dsr_ship(r, 0, 0); n uuid := tests.lat_note(r, v, '[[1, 6]]'); d uuid := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_exp(r, '5121', 7919.57), null, 'value')), jsonb_build_object('receipt_note_id', n, 'notes', 'سر المصروف')); o text := ''; t record; w text;
begin
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  o := o || public.receipt_load(c, v)::text || public.report_unreceived_purchases(c)::text || public.report_stock_slips(c, '{}')::text;
  for t in select tablename from pg_tables where schemaname = 'public' order by 1 loop
    begin execute format('select coalesce(string_agg(x::text, '' ''), '''') from public.%I x', t.tablename) into w; o := o || w; exception when insufficient_privilege then null; end;
  end loop;
  perform tests.as_postgres(); w := tests.leak_text(o);
  return next ok(length(w) > 2000 and strpos(w, 'GRN-') > 0, 'he reads his papers');
  return next is((select string_agg(p, ', ') from unnest(array['7919', '3167.83', '4751.74', 'EXD-', 'سر المصروف', 'expense_distribution', d::text]) p where strpos(case when p = d::text then o else w end, p) > 0), null, 'nothing he can read holds an amount, a number or a word of it');
  -- an old page: what he is refused names a number and no amount
  return next is(tests.lat_nerr(r, 'km_u', tests.lat_np(r, v, '[[1, 1]]', jsonb_build_object('note_date', tests.dd_today() - 1))) #> '{detail,errors,0}' ->> 'field', 'note_date', 'a receipt he dates back is refused') ;
  return next ok(strpos(tests.lat_nerr(r, 'km_u', tests.lat_np(r, v, '[[1, 1]]', jsonb_build_object('note_date', tests.dd_today() - 1)))::text, 'EXD') = 0, '... without a word of why');
end $$;

create or replace function tests.test_dsw_03_another_branch()
returns setof text language plpgsql as $$
declare r jsonb := tests.dsw_add(tests.dst_co('dsw03@x.test'), 'accb', 'accountant', 'b'); v uuid := tests.dsr_ship(r); d uuid; en uuid; z jsonb; num text; e uuid := tests.dst_exp(r, '5121', 300, null, 'b');
begin
  r := tests.dsw_add(r, 'accm', 'accountant', 'main');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 200, 'value'), jsonb_build_array(tests.dst_exp(r, '5122', 50), null, 'quantity'))); select number into num from private.expense_distributions where id = d; select entry_id into en from public.journal_lines where id = e;
  z := tests.dst_read(r, jsonb_build_object('invoice_id', v), 'accm') -> 'rows' -> 0;
  return next is(z -> 'sources' -> 0, jsonb_build_object('line_no', 1, 'amount', 200.00, 'hidden', true, 'shares', jsonb_build_array(jsonb_build_object('invoice_line_id', tests.rcp_line(v, 1), 'amount', 200.00))), 'an expense of a branch he cannot reach: its amount and nothing else of it');
  return next ok(z #>> '{sources,1,code}' = '5122' and not z -> 'sources' -> 1 ? 'hidden', '... his own branch''s in full');
  z := tests.dst_read(r, jsonb_build_object('entry_id', en), 'accb');
  return next is(z, jsonb_build_object('rows', jsonb_build_array(jsonb_build_object('number', num, 'status', 'posted', 'hidden', true, 'entry_amount', 200.00)), 'entry', '{"amount": 300.0000, "distributed": 200.00, "remaining": 100.0000}'::jsonb), 'from the expense''s side: a shipment he cannot reach is a number and what this entry gave it');
  return next is((tests.dst_rep(r, '{}', 'accb') ->> 'all_branches', tests.dst_tot(tests.dst_rep(r, '{}', 'accb')), tests.dst_rep(r) ->> 'all_branches', tests.dst_tot(tests.dst_rep(r, '{}', 'accm'))), ('false'::text, '100 0 100'::text, 'true'::text, '0 0 0'::text), 'the report: each his branches'' figures, and it says when they are not all');
end $$;

create or replace function tests.test_dsw_04_the_log()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw04@x.test'); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 9999); a jsonb; b jsonb; rd uuid; own text; his text; p text; w text; inv text; en text;
begin
  select number into inv from public.purchase_invoices where id = v; select x.number into en from public.journal_entries x join public.journal_lines l on l.entry_id = x.id where l.id = e;
  perform tests.rca_cut(c, 40); a := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 7919.5, 'value')))); perform tests.rca_cut(c, 30);
  b := tests.dst_post(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 6841, 'quantity')), jsonb_build_object('replaces', jsonb_build_object('distribution_id', a -> 'id', 'reason', 'سبب التعديل')))); perform tests.rca_cut(c, 20);
  return next is((select jsonb_agg(jsonb_build_array(action, document_number) order by id) from audit.log where company_id = c and action like 'expense_distribution_%'), jsonb_build_array(jsonb_build_array('expense_distribution_post', a -> 'number'), jsonb_build_array('expense_distribution_post', b -> 'number'), jsonb_build_array('expense_distribution_cancel', a -> 'number')), 'an edit writes both, the post first');
  return next is((select new_data - 'distribution_id' from audit.log where company_id = c and action = 'expense_distribution_post' and document_number = b ->> 'number'), jsonb_build_object('invoice_number', inv, 'date', tests.dd_today(), 'amount', 6841.00, 'transit', 0.00, 'inventory', 6841.00, 'cogs', 0.00, 'loss', 0.00, 'expenses', en,
    'sources', jsonb_build_array(jsonb_build_object('entry', en, 'account', '5121', 'amount', 6841.00, 'basis', 'quantity')), 'replaces', a -> 'number', 'reason', 'سبب التعديل'), 'the post''s event');
  return next is((select new_data - 'distribution_id' from audit.log where company_id = c and action = 'expense_distribution_cancel'), jsonb_build_object('invoice_number', inv, 'date', tests.dd_today(), 'amount', 7919.50, 'transit', 0.00, 'inventory', 7919.50, 'cogs', 0.00, 'loss', 0.00, 'reason', 'سبب التعديل', 'replaced_by', b -> 'number'), 'the cancel''s event');
  return next is((select new_data ->> 'amount' from audit.log where company_id = c and action = 'expense_distribution_cancel'), '7919.50', 'amounts with two decimals');
  perform tests.dst_cancel(r, (b ->> 'id')::uuid, 'user', 'سبب الإلغاء'); perform tests.rca_cut(c, 10);
  return next is((select jsonb_agg(new_data - 'distribution_id') from audit.log where company_id = c and action = 'expense_distribution_cancel' and document_number = b ->> 'number'), jsonb_build_array(jsonb_build_object('invoice_number', inv, 'date', tests.dd_today(), 'amount', 6841.00, 'transit', 0.00, 'inventory', 6841.00, 'cogs', 0.00, 'loss', 0.00, 'reason', 'سبب الإلغاء')), 'a plain cancel''s event');
  return next is((select string_agg(distinct table_name, ',') from audit.log where company_id = c and action like 'expense_distribution_%'), 'purchase_invoices', 'on the invoice');
  return next is((select count(*)::int from audit.log where table_name like 'expense_distribution%'), 0, 'the three tables leave no row of their own');
  rd := tests.aud_reader(c, 'dsw04r@x.test', array['inventory.cost.view']);
  foreach w in array array['operations', 'details'] loop
    select tests.leak_text(string_agg(x::text, ' ')) into own from tests.aud_walk(o, c, case w when 'operations' then '{"view": "operations"}'::jsonb else '{}'::jsonb end) x; select tests.leak_text(string_agg(x::text, ' ')) into his from tests.aud_walk(rd, c, case w when 'operations' then '{"view": "operations"}'::jsonb else '{}'::jsonb end) x;
    foreach p in array array[a ->> 'number', b ->> 'number', '7919.5', '6841', 'سبب التعديل', 'سبب الإلغاء'] loop
      return next is((strpos(own, p) > 0, strpos(coalesce(his, ''), p)), (true, 0), w || ', ' || p || ': the owner finds it, who does not see costs does not');
    end loop;
  end loop;
  return next is(((select count(*)::int from tests.aud_walk(o, c, '{"view": "operations", "number": "EXD-"}')) > 0, (select count(*)::int from tests.aud_walk(rd, c, '{"view": "operations", "number": "EXD-"}'))), (true, 0), 'nor by searching for the number');
  return next is((select count(*)::int from tests.aud_walk(o, c, jsonb_build_object('view', 'operations', 'number', b ->> 'number')) x where x ->> 'action' = 'expense_distribution_post'), 1, 'an edit is one operation, led by the new number');
end $$;

create or replace function tests.test_dsw_09_the_cost_view_alone()
returns setof text language plpgsql as $$
declare r jsonb := tests.dsw_add(tests.dst_co('dsw09@x.test'), 'cv', 'cashier'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 100); d uuid := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 40, 'value'))); q record;
begin
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (tests.tr_k(r, 'company'), 'cashier', 'inventory.cost.view', true);
  for q in select * from tests.dsw_all(r, v, d, (select entry_id from public.journal_lines where id = e), e) loop
    return next is((tests.dst_call(r, 'cv', q.sql) ->> 'code', tests.dst_call(r, 'cv', q.sql) #>> '{detail,permission}' = 'inventory.cost.view'), ('INSUFFICIENT_PERMISSION'::text, false), q.what || ': who sees costs but neither buys nor closes the year');
  end loop;
end $$;

create or replace function tests.test_dsw_10_the_search()
returns setof text language plpgsql as $$
begin
  return next is(tests.leak_text('{"id": "79197919-7919-4919-8919-791979197919", "at": "2027-01-01T05:07:19.791957+03:00", "on": "2027-01-01 05:07:19.7919+03", "code": "H7919a7919b79", "hash": "79197919791979197919791979197919"}'),
    '{"id": "#", "at": "@", "on": "@", "code": "%", "hash": "%"}', 'ids, moments, hashes and made-up codes go');
  return next is(tests.leak_text('{"day": "2027-01-01", "amount": 7919.57, "t": "7919", "number": "EXD-MAIN-007919"}'), '{"day": "2027-01-01", "amount": 7919.57, "t": "7919", "number": "EXD-MAIN-007919"}', 'figures, days and numbers stay');
end $$;

create or replace function tests.test_dsw_07_read_only()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsw07@x.test'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 100); d uuid := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 40, 'value'))); q record;
begin
  update public.companies set status = 'read_only' where id = tests.tr_k(r, 'company');
  for q in select * from tests.dsw_all(r, v, d, (select entry_id from public.journal_lines where id = e), e) loop
    return next is(coalesce(tests.dst_call(r, 'user', q.sql) ->> 'code', 'answers'), case when q.what in ('post', 'cancel') then 'SUBSCRIPTION_READ_ONLY' else 'answers' end, q.what);
  end loop;
end $$;

