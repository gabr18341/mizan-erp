-- T013 PR 4b: when a bill is due, and in which order the debts are paid (the brief's §3.4, examples 9 to 11). The day of a bill is an invoice's rule: the twins hold the two together.
--   exd_09 three due dates      exd_10 the typed day, and a supplier without terms      exd_11 one day, one due date, twelve suppliers      exd_12 thirty twins      exd_13 random ties
-- what the age report says of him: [[days late, owed], ...] in the order of payment; late; due within seven days
create or replace function tests.exd_says(r jsonb, p_sup uuid) returns jsonb language plpgsql as $$ declare v jsonb := tests.exp_age(r, p_sup); begin
  return jsonb_build_object('items', (select jsonb_agg(jsonb_build_array((x ->> 'days_past_due')::int, trim_scale((x ->> 'owed')::numeric)) order by (x ->> 'due_date')::date nulls last, (x ->> 'doc_date')::date, (x ->> 'owed')::numeric desc) from jsonb_array_elements(v -> 'items') x),
    'late', trim_scale((v ->> 'overdue')::numeric), 'd7', trim_scale((v ->> 'due_7d')::numeric)); end $$;
create or replace function tests.test_exd_09_three_due_dates()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exd09@x.test'); s uuid := tests.exp_sup(r, 'وكيل بأجل', 'SDG', 30); t date := tests.dd_today(); a jsonb; b jsonb; z jsonb; p jsonb; f text;
begin
  a := tests.exp_new(r, '5123', 1000, tests.exp_to(r, s), jsonb_build_object('tax_amount', 170, 'expense_date', t - 10, 'document_date', t - 15));
  b := tests.exp_new(r, '5123', 500, tests.exp_to(r, s), jsonb_build_object('expense_date', t - 10));
  z := tests.exp_new(r, '5123', 200, tests.exp_to(r, s), jsonb_build_object('expense_date', t - 14, 'due_date', t - 12));
  return next is((a ->> 'due_date', b ->> 'due_date', z ->> 'due_date'), ((t + 15)::text, (t + 20)::text, (t - 12)::text), 'his paper''s day and his terms; the day of recording and his terms; the day typed');
  return next is((tests.exd_says(r, s), tests.exp_bell(r)), ('{"items": [[12, 200], [-15, 1170], [-20, 500]], "late": 200, "d7": 200}'::jsonb, 1), 'late alone: the one typed');
  p := tests.exp_pay(r, s, 250);
  return next is((tests.exp_named(p), tests.exp_list(r, s), tests.exp_bell(r)), ((a #>> '{document,number}') || ':50 ' || (z #>> '{document,number}') || ':200 on account:0', '1120 500'::text, 0), 'it is paid first, then the next due; the bell is empty');
  f := tests.exp_print(r);
  return next is(tests.exp_err(r, tests.exp_pl(r, '5123', 5, tests.exp_to(r, s), jsonb_build_object('expense_date', t - 3, 'document_date', t - 7, 'due_date', t - 8))) #> '{detail,errors,0}', jsonb_build_object('field', 'due_date', 'code', 'before_bill_date', 'bill_date', t - 7), 'a day before the bill''s own is refused');
  return next is(tests.exp_print(r), f, 'nothing written');
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.supplier_upsert(tests.tr_k(r, 'company'), jsonb_build_object('id', s, 'payment_terms_days', 2)); perform tests.as_postgres();
  return next is(tests.exd_says(r, s) -> 'items', '[[-15, 1120], [-20, 500]]'::jsonb, 'his terms changed since: the days stay');
end $$;

create or replace function tests.test_exd_10_the_typed_day()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exd10@x.test'); s uuid := tests.exp_sup(r, 'مورد', 'SDG', 15); t date := tests.dd_today(); i uuid; b jsonb; p jsonb; num text;
begin
  i := tests.exp_inv(r, s, 1000, 10); select number into num from public.purchase_invoices where id = i;
  b := tests.exp_new(r, '5126', 1000, tests.exp_to(r, s), jsonb_build_object('tax_amount', 170, 'expense_date', t - 5, 'due_date', t + 2)); perform tests.exp_debt(r, s, 300);
  return next is(tests.exd_says(r, s), '{"items": [[-2, 1170], [-5, 1000], [-15, 300]], "late": 0, "d7": 2170}'::jsonb, 'the bill of five days ago is due before the invoice of ten');
  p := tests.exp_pay(r, s, 1900);
  return next is((tests.exp_named(p), tests.exd_says(r, s)), (num || ':730 ' || (b #>> '{document,number}') || ':1170 on account:0', '{"items": [[-5, 270], [-15, 300]], "late": 0, "d7": 270}'::jsonb), 'the bill whole, the invoice in part');
  perform tests.exp_vcancel(r, (p ->> 'id')::uuid); perform tests.exp_cancel(r, tests.exp_id(b));
  return next is((tests.exp_list(r, s), (select due_date from public.purchase_expenses where id = tests.exp_id(b))), ('1000 300'::text, t + 2), 'the payment cancelled, then the bill: it leaves the list and keeps its day');
  s := tests.exp_sup(r, 'بلا أجل');
  perform tests.exp_new(r, '5126', 300, tests.exp_to(r, s), jsonb_build_object('expense_date', t - 10));
  b := tests.exp_new(r, '5126', 400, tests.exp_to(r, s), jsonb_build_object('expense_date', t - 4, 'document_date', t - 20));
  return next is((b -> 'due_date', tests.exd_says(r, s)), ('null'::jsonb, '{"items": [[10, 300], [20, 400]], "late": 700, "d7": 700}'::jsonb), 'without terms: late from its day, or from his paper''s');
  return next is((select x ->> 'effective_due_date' from jsonb_array_elements(tests.exp_age(r, s) -> 'items') x where x ->> 'number' = b #>> '{document,number}'), (t - 20)::text, '... and the report names that day');
end $$;

create or replace function tests.test_exd_11_one_day()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exd11@x.test'); s uuid; i uuid; b1 jsonb; b2 jsonb; p jsonb; p2 jsonb; n int; o text[] := '{}';
begin
  for n in 1 .. 12 loop
    s := tests.exp_sup(r, 'مورد ' || n); i := tests.exp_inv(r, s, 1000, 0); b1 := tests.exp_new(r, '5126', 500, tests.exp_to(r, s)); b2 := tests.exp_new(r, '5126', 250, tests.exp_to(r, s)); perform tests.exp_debt(r, s, 300);
    o := o || concat_ws(' | ', tests.exp_list(r, s));
    p := tests.exp_pay(r, s, 400); p2 := tests.exp_pay(r, s, 500);
    o[n] := concat_ws(' | ', o[n], replace(tests.exp_named(p), b1 #>> '{document,number}', 'first'), replace(replace(tests.exp_named(p2), b1 #>> '{document,number}', 'first'), b2 #>> '{document,number}', 'second'), tests.exp_list(r, s));
  end loop;
  return next is((select string_agg(distinct x, E'\n') from unnest(o) x), '500 250 300 1000 | first:400 on account:0 | first:100 second:250 on account:150 | 150 1000', 'the bills as they were recorded, the opening, the invoice: in the list and in the payment, always');
end $$;

-- an invoice and a bill of the same days, terms and typed day
create or replace function tests.test_exd_12_twins()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exd12@x.test'); t date := tests.dd_today(); n int; k int; back int; paper date; due date; terms int; a uuid[] := '{}'; b uuid[] := '{}'; v_off int := 0; late int := 0; seen text := ''; x jsonb; y jsonb; round int;
begin
  perform setseed(0.31);
  for n in 1 .. 30 loop
    terms := case when random() < 0.35 then null else floor(random() * 40)::int end; back := floor(random() * 36)::int; paper := case when random() < 0.5 then t - back - floor(random() * 50 - 5)::int end; if paper > t then paper := t; end if;
    due := case when random() < 0.4 then coalesce(paper, t - back) + floor(random() * 50)::int end;
    a := a || tests.exp_sup(r, 'أ' || n, 'SDG', terms); b := b || tests.exp_sup(r, 'ب' || n, 'SDG', terms);
    perform tests.exp_inv(r, a[n], 100, back, jsonb_strip_nulls(jsonb_build_object('supplier_invoice_date', paper, 'due_date', due)));
    perform tests.exp_new(r, '5126', 100, tests.exp_to(r, b[n]), jsonb_build_object('expense_date', t - back, 'document_date', paper, 'due_date', due));
  end loop;
  for round in 1 .. 2 loop late := 0;
    for n in 1 .. 30 loop
      x := tests.exp_age(r, a[n]); y := tests.exp_age(r, b[n]);
      select late + case when (x ->> 'overdue')::numeric > 0 then 1 else 0 end into late;
      x := (x - array['supplier_id', 'code', 'name', 'items']) || jsonb_build_object('i', (x #> '{items,0}') - array['kind', 'invoice_id', 'credit_id', 'number', 'source_type', 'entry_number']);
      y := (y - array['supplier_id', 'code', 'name', 'items']) || jsonb_build_object('i', (y #> '{items,0}') - array['kind', 'invoice_id', 'credit_id', 'number', 'source_type', 'entry_number']);
      if x is distinct from y then v_off := v_off + 1; seen := x::text || E'\n' || y::text; end if;
    end loop;
    return next is(tests.exp_bell(r), 2 * late, 'the bell counts both');
    if round = 1 then
      return next is((v_off, seen), (0, ''::text), 'due date, the day it counts from, days late, every age, due in seven days: the same');
      return next ok(late between 8 and 27, 'some late and some not: ' || late);
      update public.suppliers set payment_terms_days = (array[null, 3, 25])[1 + (right(code, 2)::int + 1) / 2 % 3] where id = any (a || b);
    end if;
  end loop;
  return next is((v_off, seen), (0, ''::text), 'and when their terms changed afterwards');
end $$;
