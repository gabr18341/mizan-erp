-- T009 PR A (migrations 20270123000008-9): the new fields on the papers and their links, and the reports' new filters; and that no figure and no journal
-- row moves when every new field is filled. Fixtures: tests.dvw_docs / dvw / dvw_link (document_view), tests.t9a (../t9a_parties).

-- a purchase on credit, posted: 10 of the item at p_cost / 10
create or replace function tests.t9a_buy(r jsonb, p_sup uuid, p_total numeric)
returns uuid language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', p_sup, 'lines',
          jsonb_build_array(jsonb_build_object('item_id', r ->> 'a', 'qty', 10, 'unit_cost', trim_scale(p_total / 10))))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(c, v, gen_random_uuid());
  perform tests.as_postgres();
  return v;
end $$;

-- every key name of a document's answer, at any depth
create or replace function tests.t9a_keys(v jsonb)
returns text[] language sql immutable as $$
  with recursive t(x) as (
    select v
    union all
    select e.value from t, lateral (select value from jsonb_each(case when jsonb_typeof(t.x) = 'object' then t.x else '{}' end)
                                    union all select value from jsonb_array_elements(case when jsonb_typeof(t.x) = 'array' then t.x else '[]' end)) e)
  select coalesce(array_agg(distinct k), '{}') from t, lateral jsonb_object_keys(case when jsonb_typeof(t.x) = 'object' then t.x else '{}' end) k $$;

-- the figures of every report the filters touch, the statements and the trial balance, and every journal row
create or replace function tests.t9a_figures(r jsonb, cu uuid)
returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v jsonb; g text;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := jsonb_build_object('ar', public.report_ar_aging(c), 'ap', public.report_ap_aging(c), 'cust', public.customer_statement(c, cu, null, null), 'sup', public.supplier_statement(c, tests.tr_k(r, 's1'), null, null));
  foreach g in array array['day', 'branch', 'cashier', 'item', 'category', 'customer', 'payment_method'] loop
    v := v || jsonb_build_object('s_' || g, public.report_sales_summary(c, jsonb_build_object('group_by', g)));
  end loop;
  foreach g in array array['day', 'item', 'supplier'] loop
    v := v || jsonb_build_object('p_' || g, public.report_purchases_summary(c, jsonb_build_object('group_by', g)));
  end loop;
  perform tests.as_postgres();
  return v || jsonb_build_object('entries', (select jsonb_agg(to_jsonb(e) order by e.id) from public.journal_entries e where e.company_id = c),
                                 'lines', (select jsonb_agg(to_jsonb(l) order by l.id) from public.journal_lines l where l.company_id = c));
end $$;

-- ------------------------------------------------------------------ 08 the papers
create or replace function tests.test_t9a_08_papers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('t9a08@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); d jsonb := tests.dvw_docs(r); k text; m jsonb; cu uuid; before jsonb := '{}'; f1 jsonb; v jsonb; q uuid; i uuid; t text;
  c_new constant text[] := array['name_en', 'city', 'invoice_footer', 'bank_accounts', 'delivery'];
begin
  select customer_id into cu from public.sales_invoices where id = (d -> 'invoice' ->> 1)::uuid;
  for k in select jsonb_object_keys(d) loop
    before := before || jsonb_build_object(k, tests.dvw(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid) -> 'ok');
  end loop;
  return next ok(not exists (select 1 from jsonb_each(before) e where tests.t9a_keys(e.value - 'company' - 'lines') && array_remove(c_new, 'name_en')
                                                                    or (e.value -> 'customer') ? 'name_en' or (e.value -> 'branch') ? 'city'), 'nothing filled: no answer has a new key');
  perform tests.t9a_buy(r, tests.tr_k(r, 's1'), 100);
  f1 := tests.t9a_figures(r, cu);
  return next ok(jsonb_array_length(f1 -> 'lines') > 20 and jsonb_array_length(f1 #> '{ap,rows}') = 1, 'the figures compared are there');

  -- everything filled
  perform tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'name_en', 'Nile Company', 'city', 'بحري', 'category_id', tests.t9a_cat(r, 'customer', 'جملة'), 'phone2', '0911000222', 'whatsapp', '0911000333',
                                                                     'passport_no', 'PASS-9'));
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', r -> 's1', 'supplier_kind', 'imported', 'country', 'CN', 'category_id', tests.t9a_cat(r, 'supplier', 'بضائع'), 'credit_limit', 1));
  perform tests.t9a(r, 'user', 'branch_upsert', jsonb_build_object('id', r -> 'main', 'city', 'الخرطوم'));
  perform tests.t9a(r, 'user', 'warehouse_upsert', jsonb_build_object('id', r -> 'w', 'address', 'سوبا، مربع 4'));
  perform tests.t9a(r, 'user', 'company_update_settings', '{"invoice_footer":"شروط الدفع","print_bank_accounts":[{"bank_name":"بنك فيصل","account_name":"النيل","account_no":"998877"}]}');
  return next is(tests.t9a_figures(r, cu) #- '{ar}' #- '{ap}', f1 #- '{ar}' #- '{ap}', 'no figure of a report and no journal row has moved');
  return next is(tests.t9a_figures(r, cu) -> 'ar', f1 -> 'ar', '... nor the customers'' aging');
  return next is(tests.t9a_figures(r, cu) -> 'ap', f1 -> 'ap', '... nor the suppliers''');

  for k in select jsonb_object_keys(d) loop
    m := tests.dvw(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid) -> 'ok';
    return next is(tests.dvw_link(c, u, d -> k ->> 0, (d -> k ->> 1)::uuid) -> 'ok', m, k || ': the link and the member read one answer');
    return next ok(m::text !~ 'PASS-9|0911000222|0911000333|passport|phone2|whatsapp|category|credit_limit|supplier_kind', k || ': none of what stays inside');
    if k !~ '_b$' then return next is(m -> 'branch' ->> 'city', 'الخرطوم', k || ': the branch''s city'); end if;
    return next is(m ?& array['invoice_footer', 'bank_accounts'], (d -> k ->> 0) in ('sales_invoice', 'sales_quote'), k || ': the footer and the bank account on an invoice and a quote alone');
    return next is(m #>> '{document,delivery,address}', case when d -> k ->> 0 = 'purchase_order' then 'سوبا، مربع 4' end, k || ': where to deliver, on an order alone');
  end loop;
  return next is(m is not null, true, 'every document was read');
  m := tests.dvw(c, u, 'sales_invoice', (d -> 'invoice' ->> 1)::uuid) -> 'ok';
  return next is(array[m ->> 'invoice_footer', m #>> '{bank_accounts,0,account_no}'], array['شروط الدفع', '998877'], 'an invoice of before prints the footer and the account of today');
  return next is(m -> 'customer', before -> 'invoice' -> 'customer', '... and its customer as he was: no English name');
  return next is(m - array['invoice_footer', 'bank_accounts', 'branch'], (before -> 'invoice') - 'branch', '... and everything else as it was');
  return next is(tests.dvw(c, u, 'sales_quote', (d -> 'quote_draft' ->> 1)::uuid) #>> '{ok,customer,name_en}', 'Nile Company', 'a draft quote shows the customer as he is now');
  return next is(tests.dvw(c, u, 'sales_quote', (d -> 'quote_sent' ->> 1)::uuid) #>> '{ok,customer,name_en}', null, '... a sent one as he was');

  -- a new document keeps the English name of its day
  i := tests.sbi_sell(r, cu);
  return next is(tests.dvw(c, u, 'sales_invoice', i) #>> '{ok,customer,name_en}', 'Nile Company', 'a new invoice has the English name');
  perform tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('id', cu, 'name_en', 'Nile Trading'));
  return next is(tests.dvw(c, u, 'sales_invoice', i) #>> '{ok,customer,name_en}', 'Nile Company', '... and keeps it when he changes it');
  return next is((select party_snapshot ->> 'name_en' from public.sales_invoices where id = i), 'Nile Company', '... in its snapshot');
  return next ok((select not party_snapshot ?| array['passport_no', 'phone2', 'whatsapp', 'city', 'category_id'] from public.sales_invoices where id = i), 'which holds none of the others');
  -- the statement's link
  perform tests.as_user(u);
  t := public.share_link_create(c, 'customer_statement', cu);
  perform tests.as_anon();
  v := public.public_document_view(t);
  perform tests.as_postgres();
  return next is(v -> 'customer' ->> 'name_en', 'Nile Trading', 'a statement''s link has it too');
  return next is(v ?| array['invoice_footer', 'bank_accounts'], false, '... and no footer');
end $$;

-- ------------------------------------------------------------------ 09 the filters
create or replace function tests.test_t9a_09_filters()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('t9a09@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); g uuid := tests.t9a_cat(r, 'customer', 'جملة'); gs uuid := tests.t9a_cat(r, 'supplier', 'خدمات'); a uuid; b uuid; v jsonb; w jsonb; rpc text; f text; bad jsonb;
  s1 uuid := tests.tr_k(r, 's1'); s3 uuid;
begin
  a := (tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('name', 'أ', 'credit_limit', 1000000, 'city', 'Port Sudan', 'category_id', g)) ->> 'id')::uuid;
  b := (tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('name', 'ب', 'credit_limit', 1000000, 'city', 'Port Sudan North')) ->> 'id')::uuid;
  perform tests.sbi_sell(r, a); perform tests.sbi_sell(r, a); perform tests.sbi_sell(r, b);
  perform tests.as_user(u);
  v := public.report_ar_aging(c);
  w := public.report_ar_aging(c, '{"city":" port sudan "}');
  return next is((select jsonb_agg(x -> 'customer_id') from jsonb_array_elements(w -> 'rows') x), jsonb_build_array(a), 'the aging of one city: the whole name, whatever the case');
  return next is(w -> 'rows' -> 0, (select x from jsonb_array_elements(v -> 'rows') x where x ->> 'customer_id' = a::text), '... its row the same as without the filter');
  return next is(w #>> '{totals,0,balance}', w #>> '{rows,0,balance}', '... the totals of the rows shown');
  return next is((select jsonb_agg(x -> 'customer_id') from jsonb_array_elements(public.report_ar_aging(c, jsonb_build_object('category_id', g)) -> 'rows') x), jsonb_build_array(a), 'of one category');
  return next is(jsonb_array_length(public.report_ar_aging(c, jsonb_build_object('category_id', gs)) -> 'rows'), 0, 'a category of nobody: nobody');
  return next is(public.report_ar_aging(c, '{"city":"","category_id":null}') -> 'rows', v -> 'rows', 'a blank filter is none');
  v := public.report_sales_summary(c, '{"group_by":"customer"}');
  w := public.report_sales_summary(c, jsonb_build_object('group_by', 'customer', 'customer_category_id', g));
  return next is(w -> 'rows', (select jsonb_agg(x) from jsonb_array_elements(v -> 'rows') x where x ->> 'key' = a::text), 'the sales of one category of customers');
  return next is(array[w #>> '{totals,sales}', w #>> '{totals,invoices}'], array[w #>> '{rows,0,sales}', '2'], '... and their totals');

  -- suppliers: two with an opening balance, two with an invoice
  s3 := (public.supplier_upsert(c, '{"name":"مورد كسلا","supplier_kind":"local"}'::jsonb) ->> 'id')::uuid;
  perform public.supplier_upsert(c, jsonb_build_object('id', s1, 'supplier_kind', 'imported', 'country', 'CN', 'category_id', gs));
  perform tests.t9a_buy(r, s1, 100); perform tests.t9a_buy(r, s3, 70);
  perform tests.as_user(u);
  v := public.report_ap_aging(c);
  return next is(jsonb_array_length(v -> 'rows'), 2, 'two suppliers are owed');
  for f, bad in select * from (values ('supplier_kind', '"imported"'::jsonb), ('country', '"CN"'), ('category_id', to_jsonb(gs))) t(x, y) loop
    w := public.report_ap_aging(c, jsonb_build_object(f, bad));
    return next is(w -> 'rows', (select jsonb_agg(x) from jsonb_array_elements(v -> 'rows') x where x ->> 'supplier_id' = s1::text), 'what is owed, by ' || f);
    return next is(w #>> '{totals,0,balance}', w #>> '{rows,0,balance}', '... and its totals');
    w := public.report_purchases_summary(c, jsonb_build_object('group_by', 'supplier', f, bad));
    return next is((select jsonb_agg(x -> 'key') from jsonb_array_elements(w -> 'rows') x), jsonb_build_array(s1), 'the purchases, by ' || f);
    return next is(w #>> '{totals,net}', w #>> '{rows,0,net}', '... and their totals');
  end loop;
  return next is((select jsonb_agg(x -> 'supplier_id') from jsonb_array_elements(public.report_ap_aging(c, '{"supplier_kind":"local","country":"SD"}') -> 'rows') x), jsonb_build_array(s3), 'two filters together');
  -- shapes
  for rpc, f, bad in select * from (values ('report_ar_aging', 'city', '5'::jsonb), ('report_ar_aging', 'category_id', '"x"'), ('report_ap_aging', 'supplier_kind', '"x"'), ('report_ap_aging', 'country', '"cn"'), ('report_ap_aging', 'category_id', '1'),
      ('report_purchases_summary', 'supplier_kind', '1'), ('report_purchases_summary', 'country', '"China"'), ('report_purchases_summary', 'category_id', '"x"'), ('report_sales_summary', 'customer_category_id', '"x"')) t(x, y, z) loop
    return next is(tests.t9a_err(tests.t9a(r, 'user', rpc, jsonb_build_object(f, bad))), f || ':invalid', rpc || ' ' || f || ' ' || bad::text || ': refused');
    return next is(tests.t9a(r, 'user', rpc, '{"colour":1}') #>> '{detail,errors,0,code}', 'unknown_key', '... and an unknown key as before');
  end loop;
  return next is(tests.t9a(r, 'cash_u', 'report_ap_aging', '{"supplier_kind":"local"}') ->> 'code', 'INSUFFICIENT_PERMISSION', 'a filter opens the report to nobody');
end $$;

-- ------------------------------------------------------------------ 10 the filters on returns: another customer's or supplier's return is not taken off
create or replace function tests.test_t9a_10_filters_on_returns()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.dvw_new('t9a10@x.test'); c uuid := tests.tr_k(r, 'company'); g uuid := tests.t9a_cat(r, 'customer', 'جملة'); gs uuid := tests.t9a_cat(r, 'supplier', 'خدمات');
  a uuid; b uuid; s1 uuid := tests.tr_k(r, 's1'); s3 uuid; w jsonb; k text; f text; val jsonb;
begin
  a := (tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('name', 'أ', 'credit_limit', 1000000, 'category_id', g)) ->> 'id')::uuid;
  b := (tests.t9a(r, 'user', 'customer_upsert', jsonb_build_object('name', 'ب', 'credit_limit', 1000000)) ->> 'id')::uuid;
  perform tests.sbi_sell(r, a); perform tests.ssn_return(r, tests.sbi_sell(r, a));   -- 200 sold, 100 returned
  perform tests.ssn_return(r, tests.sbi_sell(r, b));                                  -- another customer's: 100 sold, 100 returned
  foreach k in array array['customer', 'day', 'branch', 'cashier', 'item'] loop
    w := tests.t9a(r, 'user', 'report_sales_summary', jsonb_build_object('group_by', k, 'customer_category_id', g));
    return next is(array[jsonb_array_length(w -> 'rows')::numeric, (w #>> '{rows,0,sales}')::numeric, (w #>> '{rows,0,returns}')::numeric, (w #>> '{rows,0,net}')::numeric], array[1, 200, 100, 100]::numeric[],
                   'sales by ' || k || ', one category of customers: its own return alone in the rows');
    return next is(array[(w #>> '{totals,sales}')::numeric, (w #>> '{totals,returns}')::numeric, (w #>> '{totals,net}')::numeric], array[200, 100, 100]::numeric[], '... and in the totals');
  end loop;

  s3 := (tests.t9a(r, 'user', 'supplier_upsert', '{"name":"مورد كسلا","supplier_kind":"local"}') ->> 'id')::uuid;
  perform tests.t9a(r, 'user', 'supplier_upsert', jsonb_build_object('id', s1, 'supplier_kind', 'imported', 'country', 'CN', 'category_id', gs));
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', tests.t9a_buy(r, s1, 100), 'amount', 10));
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', tests.t9a_buy(r, s3, 70), 'amount', 25));
  perform tests.as_postgres();
  for f, val in select * from (values ('supplier_kind', '"imported"'::jsonb), ('country', '"CN"'), ('category_id', to_jsonb(gs))) t(x, y) loop
    foreach k in array array['supplier', 'day'] loop
      w := tests.t9a(r, 'user', 'report_purchases_summary', jsonb_build_object('group_by', k, f, val));
      return next is(array[jsonb_array_length(w -> 'rows')::numeric, (w #>> '{rows,0,returns}')::numeric, (w #>> '{rows,0,net}')::numeric], array[1, 10, 90]::numeric[], 'purchases by ' || k || ', by ' || f || ': that supplier''s return alone in the rows');
      return next is(array[(w #>> '{totals,returns}')::numeric, (w #>> '{totals,net}')::numeric], array[10, 90]::numeric[], '... and in the totals');
    end loop;
  end loop;
end $$;
