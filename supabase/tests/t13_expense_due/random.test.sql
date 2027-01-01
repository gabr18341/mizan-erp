-- T013 PR 4b: random debts of one day, and random histories, with the real functions.
-- what does not hold of a company's debts: each bill and invoice, on its own page, is what the list says
create or replace function tests.exh_off(r jsonb) returns text language sql stable as $$
  with o as materialized (select * from private.supplier_open_items(tests.tr_k(r, 'company'))),
  b as (select b.number, b.amount + b.tax_amount - private.document_allocated(b.company_id, 'supplier_credit', l.id) as own, coalesce(o.owed, 0) as listed from public.purchase_expenses b join public.journal_lines l on l.entry_id = b.journal_entry_id and l.party_id is not null left join o on o.doc_id = l.id where b.company_id = tests.tr_k(r, 'company') and b.status = 'posted'
    union all select i.number, i.balance_due - private.document_allocated(i.company_id, 'purchase_invoice', i.id), coalesce(o.owed, 0) from public.purchase_invoices i left join o on o.doc_id = i.id where i.company_id = tests.tr_k(r, 'company') and i.status = 'posted')
  select string_agg(number || ' ' || own || ' <> ' || listed, ', ') from b where own <> listed or own < 0 $$;
create or replace function tests.test_exh_01_ties()
returns setof text language plpgsql as $$
declare r jsonb := tests.dst_co('exh01@x.test'); t date := tests.dd_today(); s uuid; n int; k int; back int; due date; owed numeric; pays int := 0; bad text;
begin
  perform setseed(0.77);
  for n in 1 .. 15 loop
    s := tests.exp_sup(r, 'مورد ' || n, 'SDG', case when random() < 0.5 then 5 end);
    for k in 1 .. 6 loop back := floor(random() * 2)::int; due := case when random() < 0.6 then t + floor(random() * 2)::int end;
      if random() < 0.35 then perform tests.exp_inv(r, s, 10 * (1 + floor(random() * 30))::int, back, jsonb_strip_nulls(jsonb_build_object('due_date', due))); else perform tests.exp_new(r, '5126', 10 * (1 + floor(random() * 30))::int, tests.exp_to(r, s), jsonb_build_object('expense_date', t - back, 'due_date', due)); end if; end loop;
    perform tests.exp_opening(r, s, 10 * (1 + floor(random() * 30))::int);
    loop select coalesce(sum(o.owed), 0) into owed from private.supplier_open_items(tests.tr_k(r, 'company'), s) o; exit when owed = 0;
      perform tests.exp_pay(r, s, least(owed, 10 * (1 + floor(random() * 50))::int)); pays := pays + 1; bad := coalesce(bad, tests.exh_off(r)); end loop;
  end loop;
  return next is(bad, null, 'after every payment each page says what the list says');
  return next ok(pays > 40, pays || ' payments');
end $$;

-- one history: bills, expenses paid, payments of both currencies, distributions, their cancels, rates with decimals
create or replace function tests.exh_run(p_n int, p_steps int) returns text language plpgsql as $$
declare r jsonb := tests.dst_co('exh' || p_n || '@x.test'); c uuid := tests.tr_k(r, 'company'); t date := tests.dd_today(); v uuid := tests.dsr_ship(r, 21); s uuid[]; i int; x numeric; k uuid; cur text; rate numeric; w jsonb; bad text; z record; bills int := 0; pays int := 0; named int := 0; offs int := 0; spread int := 0; parts int;
begin
  s := array[tests.exp_sup(r, 'ج1', 'SDG', 10), tests.exp_sup(r, 'ج2'), tests.exp_sup(r, 'د1', 'USD', 7), tests.exp_sup(r, 'د2', 'USD')];
  for i in 0 .. 20 loop perform tests.exp_rate(r, 2400 + round((random() * 300)::numeric, 2), 21 - i); end loop;
  for i in 1 .. p_steps loop
    x := random(); k := s[1 + floor(random() * 4)::int]; select currency into cur from public.suppliers where id = k;
    if x < 0.34 then
      w := tests.exp_new(r, (array['5120', '5122', '5123', '5126'])[1 + floor(random() * 4)::int], round((1 + random() * case cur when 'USD' then 900 else 90000 end)::numeric, 2), tests.exp_to(r, k), case when random() < 0.5 then jsonb_build_object('tax_amount', round((0.5 + random() * 0.4)::numeric, 2)) else '{}'::jsonb end || jsonb_build_object('expense_date', t - floor(random() * 20)::int)); bills := bills + 1;
    elsif x < 0.42 then
      perform tests.exp_new(r, '5122', round((1 + random() * 500)::numeric, 2), tests.exp_box(r, (array['box', 'usdbox'])[1 + floor(random() * 2)::int]), jsonb_build_object('expense_date', t - floor(random() * 20)::int));
    elsif x < 0.66 then
      select coalesce(sum(o.owed), 0) into x from private.supplier_open_items(c, k) o;
      if x > 0 then x := greatest(round(x * (0.2 + random() * 0.8)::numeric, 2), 0.01); rate := private.current_rate(c, 'USD', clock_timestamp());
        if cur = 'USD' and random() < 0.5 then perform tests.exp_pay(r, k, round(x * rate, 2)); else perform tests.exp_pay(r, k, x, case cur when 'USD' then 'usdbox' else 'box' end); end if; pays := pays + 1; end if;
    elsif x < 0.74 then       -- one bill by hand
      select o.doc_id, o.owed into z from private.supplier_open_items(c, k) o where o.owed > 0 order by o.owed limit 1;
      if found then perform tests.exp_pay(r, k, z.owed, case cur when 'USD' then 'usdbox' else 'box' end, jsonb_build_array(jsonb_build_array('supplier_credit', z.doc_id, z.owed))); named := named + 1; end if;
    elsif x < 0.80 then
      select id into k from public.vouchers where company_id = c and status = 'posted' and type = 'payment' order by number desc limit 1; if found then perform tests.exp_vcancel(r, k); offs := offs + 1; end if;
    elsif x < 0.88 then
      w := tests.dst_rep(r) #> '{rows,0}'; if w is not null then perform tests.dst_new(r, v, jsonb_build_array(jsonb_build_array(w -> 'journal_line_id', null, 'value'))); spread := spread + 1; end if;
    elsif x < 0.92 then
      select id into k from private.expense_distributions where company_id = c and status = 'posted' order by number desc limit 1; if found then perform tests.dst_cancel(r, k); end if;
    elsif x < 0.97 then
      for z in select id from public.purchase_expenses where company_id = c and status = 'posted' order by number desc limit 2 loop
        w := tests.exp_cerr(r, z.id); if w ->> 'code' not in ('IN_USE', 'VALIDATION_FAILED') then return 'a cancel refused: ' || w::text; elsif w is null then offs := offs + 1; end if; end loop;
    else perform tests.exp_rate(r, 2400 + round((random() * 300)::numeric, 2)); end if;
    bad := tests.exh_off(r); if bad is not null then return 'step ' || i || ': ' || bad; end if;
  end loop;
  bad := tests.exp_broken(r); if bad is not null then return bad; end if;
  for i in 1 .. 4 loop
    select coalesce(sum(o.owed), 0) into x from private.supplier_open_items(c, s[i]) o;
    if x > 0 then perform tests.exp_pay(r, s[i], x, case when i > 2 then 'usdbox' else 'box' end); end if;
    -- a dollar debt paid in parts may leave a piastre for each part, as an invoice's does
    select count(*) into parts from public.voucher_allocations a join public.vouchers y on y.id = a.voucher_id where y.party_id = s[i] and y.status = 'posted' and a.currency = 'USD';
    select sum(l.credit - l.debit) into x from public.journal_lines l where l.party_id = s[i];
    if tests.exp_ledger(r, s[i]) not like '0 USD%' or abs(x) > 0.01 * parts then return 'paid whole, and left: ' || tests.exp_ledger(r, s[i]); end if;
  end loop;
  return format('ok %s %s %s %s %s', bills, pays, named, offs, spread);
end $$;
create or replace function tests.test_exh_02_histories()
returns setof text language plpgsql as $$
declare n int; v text; o text := ''; k int[] := '{0,0,0,0,0}'; i int;
begin
  perform setseed(0.41);
  for n in 1 .. 12 loop v := tests.exh_run(n, 20);
    if v like 'ok %' then for i in 1 .. 5 loop k[i] := k[i] + split_part(v, ' ', i + 1)::int; end loop; else o := o || n || ': ' || v || E'\n'; end if; end loop;
  return next is(o, '', 'twelve histories of twenty steps: a bill is what was paid of it and what the list says; the tax report is the bills that stand; paid whole, nobody is owed');
  return next ok(k[1] >= 50 and k[2] >= 25 and k[3] >= 5 and k[4] >= 5 and k[5] >= 8, 'bills, payments, by hand, cancels, distributions: ' || array_to_string(k, ' '));
end $$;
