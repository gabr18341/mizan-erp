-- T013 PR 4b, fix round 1 (security H1): what a supplier's statement says of a bill, to a payer and on the paper that the supplier is given.
-- the statement is read by a payer who reads no bill, and is printed for the supplier: of a bill it says what it says of an invoice, the number and the supplier's own, and no more
create or replace function tests.test_exs_01_the_statement()
returns setof text language plpgsql as $$
declare r jsonb := tests.exp_who(tests.dst_co('exs01@x.test'), 'acc', 'accountant'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.exp_sup(r, 'وكيل'); u uuid := tests.exp_sup(r, 'Agent', 'USD'); b jsonb; i uuid; st jsonb; x text; n int;
begin
  i := tests.exp_inv(r, s, 1000, 0, '{"supplier_invoice_no": "AG-77"}'); perform tests.as_postgres();
  b := tests.exp_new(r, '5123', 300.25, tests.exp_to(r, s), '{"tax_amount": 51.04, "description": "سر المصروف", "reference": "AG-77"}');
  perform tests.exp_new(r, '5123', 998.77, tests.exp_to(r, u), '{"tax_amount": 169.79, "description": "سر الدولار", "reference": "US-9"}'); perform tests.exp_new(r, '5122', 77.31, tests.exp_to(r, u));
  perform tests.exp_new(r, '5122', 44.13, tests.exp_box(r, 'box'), '{"description": "سر المدفوع"}');
  insert into public.company_role_overrides (company_id, role_code, permission, granted) select c, 'accountant', p, false from unnest(array['purchases.invoice.post', 'purchases.order.create', 'purchases.return.post', 'purchases.suppliers.manage', 'accounting.journal.post', 'reports.profit.view']) p;
  perform tests.as_user(tests.tr_k(r, 'acc'));
  return next is(((select count(*)::int from public.purchase_expenses), (select count(*)::int from public.journal_entries)), (0, 0), 'he pays, and reads neither bills nor entries');
  st := public.supplier_statement(c, u); perform tests.as_postgres();
  return next is((select string_agg(regexp_replace(y ->> 'description', '[0-9]{6}', '#') || ' = ' || trim_scale((y ->> 'credit')::numeric), ', ' order by y ->> 'number') from jsonb_array_elements(st -> 'rows') y), 'فاتورة مصروف IEX-MAIN-# - US-9 = 1168.56, فاتورة مصروف IEX-MAIN-# = 77.31', 'dollars: the numbers and what is owed');
  perform tests.as_user(tests.tr_k(r, 'acc')); x := st::text || public.supplier_statement(c, s)::text; perform tests.as_postgres();
  return next is((select string_agg(p, ', ') from unnest(array['998.77', '169.79', '300.25', '51.04', '44.13', 'USD -', 'سر ', (select name_ar from public.accounts where company_id = c and code = '5123'), (select name_ar from public.accounts where company_id = c and code = '5122')]) p where strpos(x, p) > 0), null, 'no amount before tax, no tax, no kind, no description, nothing paid from a box');
  perform tests.exp_cancel(r, tests.exp_id(b), 'user', 'خطأ'); perform tests.as_user(tests.tr_k(r, 'user')); perform public.purchase_invoice_cancel(c, i, 'خطأ');
  perform tests.as_user(tests.tr_k(r, 'acc')); st := public.supplier_statement(c, s); perform tests.as_postgres();
  select string_agg(distinct q.t, ' | ' order by q.t), count(*) into x, n from (select regexp_replace(regexp_replace(y ->> 'description', '(مشتريات|مصروف) (PUR|IEX)', 'X'), '[0-9]{6}', '#', 'g') as t from jsonb_array_elements(st -> 'rows') y) q;
  return next is((x, n), ('عكس JV-MAIN-#: خطأ | فاتورة X-MAIN-# - AG-77'::text, 4), 'a bill and an invoice, recorded and cancelled: the same words');
  return next is((select string_agg(distinct regexp_replace(y ->> 'memo', '[0-9]{6}', '#'), ' | ') from jsonb_array_elements(st -> 'rows') y), 'فاتورة مشتريات PUR-MAIN-# - AG-77', 'the line''s own note: an invoice repeats its words there, a bill has none');
  return next is((select string_agg(coalesce(l.memo, '-'), ', ' order by l.line_no) from public.journal_lines l where l.entry_id = (b ->> 'entry_id')::uuid), 'سر المصروف, -, -', 'the description is on the line of the expense alone');
end $$;

-- who distributes reads the description where it is now: shown with the number, and found by either, by the supplier's number and by the dollars
create or replace function tests.test_exs_02_the_report()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exs02@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.exp_sup(r, 'Agent', 'USD'); b jsonb; e jsonb; x text; q text; rd uuid; w text;
begin
  b := tests.exp_new(r, '5123', 998.77, tests.exp_to(r, u), '{"tax_amount": 169.79, "description": "حاوية السكر", "reference": "US-9"}'); e := tests.exp_new(r, '5122', 77.31, tests.exp_to(r, u)); perform tests.exp_new(r, '5122', 44.13, tests.exp_box(r, 'box'), '{"description": "حاوية أخرى"}');
  foreach q in array array['حاوية السكر', '998.77 USD', 'US-9', b #>> '{document,number}', 'حاوية'] loop
    perform tests.as_user(tests.tr_k(r, 'user')); select string_agg(y ->> 'description', ' | ' order by y ->> 'number') into w from jsonb_array_elements(public.report_unallocated_import_expenses(c, jsonb_build_object('search', q)) -> 'rows') y; perform tests.as_postgres();
    return next ok(w like 'فاتورة مصروف ' || (b #>> '{document,number}') || ' - US-9 - 998.77 USD - حاوية السكر' || case when q = 'حاوية' then ' | %' else '' end, 'found by ' || q);
  end loop;
  perform tests.as_user(tests.tr_k(r, 'user')); select y ->> 'description' into w from jsonb_array_elements(public.report_unallocated_import_expenses(c, '{"search": "77.31"}') -> 'rows') y; perform tests.as_postgres();
  return next is(w, 'فاتورة مصروف ' || (e #>> '{document,number}') || ' - 77.31 USD', 'without a word of its own: its number and its dollars');
  rd := tests.aud_reader(c, 'exs02r@x.test', array['inventory.cost.view']); select tests.leak_text(string_agg(y::text, ' ')) into x from tests.aud_walk(rd, c, '{}') y;
  return next is((select string_agg(p, ', ') from unnest(array['حاوية السكر', '998.77', 'IEX-']) p where strpos(coalesce(x, ''), p) > 0), null, 'the log, to who does not see costs: none of it');
end $$;
