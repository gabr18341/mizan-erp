-- T013 PR 4a, fix round 1: dsr_09 a request's id used by a cancel      dsr_10 a credit dated after today      dsr_11 a pay component      dsr_12 a taxed price credit, to the piastre
--   dsr_13 what an account of an import expense is known by      dsr_14 the tax beside an expense under edit
create or replace function tests.test_dsr_09_a_used_id()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr09@x.test'); v uuid := tests.dsr_ship(r); e uuid := tests.dst_exp(r, '5121', 100); s jsonb := jsonb_build_array(jsonb_build_array(e, 10, 'value')); q uuid := gen_random_uuid(); d uuid; f text; no jsonb := '{"code": "VALIDATION_FAILED", "detail": {"errors": [{"field": "request_id", "code": "conflict"}]}}';
begin
  perform tests.dst_cancel(r, tests.dst_new(r, v, s), 'user', 'خطأ', q); d := tests.dst_new(r, v, s); f := tests.dst_print(r);
  return next is(tests.dst_err(r, tests.dst_pl(v, s, jsonb_build_object('request_id', q, 'replaces', jsonb_build_object('distribution_id', d, 'reason', 'x')))), no, 'an edit by the id of an earlier cancel');
  return next is(tests.dst_err(r, tests.dst_pl(v, s, jsonb_build_object('request_id', q))), no, '... and a new distribution');
  return next is(tests.dst_print(r), f, 'nothing written');
end $$;

create or replace function tests.test_dsr_10_a_credit_to_come()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr10@x.test'); t date := tests.dd_today(); v uuid; e uuid; z jsonb;
begin
  perform tests.dd_cover(tests.tr_k(r, 'company'), t + 1); perform tests.as_postgres();
  v := tests.dsr_ship(r); e := tests.dst_exp(r, '5121', 100); perform tests.dst_jv(r, '[["5121", -40]]', t + 1);
  z := tests.dst_rep(r);
  return next is((z #> '{rows,0,remaining}', z #> '{rows,0,available}', tests.dst_tot(z)), ('100'::jsonb, '60'::jsonb, '100 0 100'::text), 'the picker knows of a credit dated tomorrow; the report''s totals are of today');
  return next is(tests.dst_err(r, tests.dst_pl(v, jsonb_build_array(jsonb_build_array(e, 60.01, 'value')))) #> '{detail,errors}', '[{"field": "sources", "line": 1, "code": "exceeds_balance", "account": "5121", "balance": 60}]', '... as the post does');
  return next is(tests.dst_rep(r, jsonb_build_object('date_to', t)) #> '{rows,0,available}', '100'::jsonb, 'the report as of a day is of that day');
  perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(e, 60, 'value')));
  return next is(tests.dst_rep(r) #> '{rows,0,available}', '0'::jsonb, 'what the picker offered is taken, and nothing more');
end $$;

create or replace function tests.test_dsr_11_pay_component()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr11@x.test'); c uuid := tests.tr_k(r, 'company'); p jsonb := '{"name_ar": "بدل", "kind": "allowance", "calc": "fixed", "rate": 10}'; n int; k uuid; no jsonb := '[{"field": "expense_account_id", "code": "import_account"}]';
begin
  select count(*) into n from public.pay_components where company_id = c;
  return next is(tests.dst_call(r, 'user', format('select public.pay_component_upsert(%L, %L::jsonb)', c, p || jsonb_build_object('expense_account_id', tests.dst_acc(r, '5121')))) #> '{detail,errors}', no, 'an import account is not for salaries');
  return next is((select count(*)::int from public.pay_components where company_id = c), n, 'nothing written');
  perform tests.as_user(tests.tr_k(r, 'user')); k := (public.pay_component_upsert(c, p || jsonb_build_object('expense_account_id', tests.dst_acc(r, '5222'))) ->> 'id')::uuid; perform tests.as_postgres();
  return next is(tests.dst_call(r, 'user', format('select public.pay_component_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', k, 'expense_account_id', tests.dst_acc(r, '5125')))) #> '{detail,errors}', no, '... nor by an edit of one');
  return next is(tests.dst_call(r, 'user', format('select public.pay_component_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', k, 'rate', 11))), null, 'another edit of it goes');
end $$;

-- the import guard stands on every return: it lets an ordinary one through as it is
create or replace function tests.test_dsr_12_taxed_credit()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr12@x.test'); c uuid := tests.tr_k(r, 'company'); tx uuid; v uuid; q record; x public.purchase_returns%rowtype;
begin
  perform tests.as_user(tests.tr_k(r, 'user')); tx := (public.tax_upsert(c, '{"name_ar": "ض", "rate": 17, "is_inclusive": false}') ->> 'id')::uuid; perform tests.as_postgres();
  for q in select * from (values ('immediate'), ('later')) z(mode) loop
    v := (tests.pin_posted(r, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'receipt_mode', q.mode, 'lines', jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100, jsonb_build_object('tax_id', tx))))) ->> 'id')::uuid;
    perform tests.as_user(tests.tr_k(r, 'user'));
    perform public.purchase_return_post(c, jsonb_build_object('invoice_id', v, 'kind', 'price_credit', 'amount', 33.33, 'tax_id', tx), gen_random_uuid()); perform tests.as_postgres();
    select * into x from public.purchase_returns where original_invoice_id = v;
    return next is((x.tax_total, x.total), (5.67::numeric, 39.00::numeric), q.mode || ': 33.33 and its 17 %');
    return next is((select (sum(l.debit) - sum(l.credit), max(l.debit)) from public.journal_lines l where l.entry_id = x.journal_entry_id), (0::numeric, 39::numeric), '... and its entry');
  end loop;
end $$;

create or replace function tests.test_dsr_13_known_by_its_name()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr13@x.test'); c uuid := tests.tr_k(r, 'company'); g uuid; q record; b text;
begin
  select parent_id into g from public.accounts where company_id = c and code = '5121'; delete from public.accounts where company_id = c and code in ('5121', '5122');
  for q in select * from (values ('5121', 'جمارك', true, 'value'), ('5122', 'حساب آخر', true, null), ('5122', 'شحن دولي', false, null)) z(code, name, cost, want) loop
    insert into public.accounts (company_id, parent_id, code, name_ar, type, is_group, normal_balance, is_cost_sensitive) values (c, g, q.code, q.name, 'expense', false, 'debit', q.cost) returning import_basis into b;
    return next is(b, q.want, format('%s «%s», cost account %s', q.code, q.name, q.cost));
    delete from public.accounts where company_id = c and code = q.code;
  end loop;
end $$;

create or replace function tests.test_dsr_14_its_tax()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('dsr14@x.test'); c uuid := tests.tr_k(r, 'company'); v uuid := tests.dsr_ship(r); a uuid; e uuid; d uuid;
begin
  select account_id into a from public.account_mappings where company_id = c and key = 'tax_input'; e := tests.dst_jv(r, jsonb_build_array('["5121", 100]'::jsonb, jsonb_build_array((select code from public.accounts where id = a), 17)));
  return next is(tests.dst_rep(r) #> '{rows,0,tax}', '17'::jsonb, 'the picker says the tax of the entry');
  d := tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(tests.dst_lid(e, '5121'), 40, 'value'), jsonb_build_array(tests.dst_exp(r, '5122', 5), null, 'value')));
  return next is((select jsonb_agg(x -> 'tax') from jsonb_array_elements(tests.dst_read(r, jsonb_build_object('distribution_id', d)) #> '{rows,0,sources}') x), '[17, 0]'::jsonb, '... and so does a distribution, for its edit');
end $$;
