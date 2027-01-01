-- YR-1 (20270204000001): debts of one date and one due date are paid, and listed as paid, in ONE order: due date, date, a debt that is not an invoice
-- (an opening balance) before an invoice, posting time, number, id. Before it the lists put such a tie in the order of random ids.
--   oit_01 customer: opening 1,000 + invoice 300 of one day, receipts of 500 and 800     oit_02 supplier: the same with payments
--   oit_03 customer: two invoices of one day and 100 on account                          oit_04 supplier: the same
-- Every scenario is played with new parties until BOTH orders of the two ids were met, so chance cannot pass it; each answer is the set of the different
-- answers met. «listed» is private.*_open_items (one party = the whole company's pass); «open» is the invoice less what is allocated to it (its page).
-- Helpers: nav_openings (n5o_*), receivables (rcp_*), purchases_payments (ppay_*).

-- owed of an item in the one-party pass; raises when the company-wide pass says another figure
create or replace function tests.oit_owed(p_side text, p_company uuid, p_party uuid, p_doc uuid)
returns numeric language plpgsql as $$
declare v_one numeric; v_all numeric;
begin
  perform tests.as_postgres();
  if p_side = 'customer' then
    v_one := (select o.owed from private.customer_open_items(p_company, p_party) o where o.doc_id = p_doc);
    v_all := (select o.owed from private.customer_open_items(p_company) o where o.doc_id = p_doc);
  else
    v_one := (select o.owed from private.supplier_open_items(p_company, p_party) o where o.doc_id = p_doc);
    v_all := (select o.owed from private.supplier_open_items(p_company) o where o.doc_id = p_doc);
  end if;
  if v_one is distinct from v_all then raise exception 'the two passes differ: % and %', v_one, v_all; end if;
  return trim_scale(coalesce(v_one, 0));
end $$;

-- the kinds and dates of what is listed, as they are listed: both items on one date and one due date
create or replace function tests.oit_tied(p_side text, p_company uuid, p_party uuid)
returns boolean language plpgsql as $$
begin
  perform tests.as_postgres();
  return case when p_side = 'customer' then (select count(*) = 2 and count(distinct (o.doc_date, o.due_date)) = 1 from private.customer_open_items(p_company, p_party) o where o.kind <> 'credit')
              else (select count(*) = 2 and count(distinct (o.doc_date, o.due_date)) = 1 from private.supplier_open_items(p_company, p_party) o where o.kind <> 'advance') end;
end $$;

create or replace function tests.oit_cust(r jsonb, p_n int)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return (public.customer_upsert(tests.tr_k(r, 'company'), jsonb_build_object('name', 'عميل التعادل ' || p_n, 'currency', 'SDG', 'payment_terms_days', 30)) ->> 'id')::uuid;
end $$;

create or replace function tests.oit_sup(r jsonb, p_n int)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return (public.supplier_upsert(tests.tr_k(r, 'company'), jsonb_build_object('name', 'مورد التعادل ' || p_n, 'currency', 'SDG', 'payment_terms_days', 30)) ->> 'id')::uuid;
end $$;

create or replace function tests.oit_pur_open(p_inv uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select trim_scale(balance_due - private.document_allocated(company_id, 'purchase_invoice', id)) from public.purchase_invoices where id = p_inv);
end $$;

-- ------------------------------------------------------------------ 01 customer: an opening and an invoice
create or replace function tests.test_oit_01_customer_opening_and_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('oit01@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date; k uuid; d uuid; i uuid; op jsonb; rc jsonb;
  tied boolean := true; lo int := 0; hi int := 0; a text[] := '{}'; b text[] := '{}'; eq numeric[] := '{}';
begin
  for n in 1..60 loop
    k := tests.oit_cust(r, n);
    op := tests.n5o_set(r, 'acc_u', jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', k, 'branch_id', r ->> 'main',
                                                       'lines', jsonb_build_array(jsonb_build_object('amount', 1000, 'due_date', od + 30))));
    perform tests.as_postgres();
    d := (select l.id from public.journal_lines l where l.company_id = c and l.entry_id = (op ->> 'entry_id')::uuid and l.party_id = k);
    i := tests.rcp_inv(r, k, 300, od);
    tied := tied and tests.oit_tied('customer', c, k);
    if d < i then lo := lo + 1; else hi := hi + 1; end if;
    rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, k, 500));
    a := a || format('listed %s and %s, open %s', tests.oit_owed('customer', c, k, d), tests.oit_owed('customer', c, k, i), trim_scale(tests.rcp_open(i)));
    rc := tests.rcp_post(r, 'user', tests.rcp_pl(r, k, 800));
    b := b || format('listed %s and %s, open %s, allocated %s', tests.oit_owed('customer', c, k, d), tests.oit_owed('customer', c, k, i), trim_scale(tests.rcp_open(i)),
                     coalesce(trim_scale((rc -> 'allocations' -> 0 ->> 'amount')::numeric), 0));
    eq := eq || tests.rcp_eq(r, 'user', k);
    exit when lo > 0 and hi > 0;
  end loop;
  return next ok(tied and lo > 0 and hi > 0, 'one date and one due date, and both orders of the ids were met');
  return next is((select array_agg(distinct x) from unnest(a) x), array['listed 500 and 300, open 300'], 'a receipt of 500 pays the opening: it owes 500, the invoice 300');
  return next is((select array_agg(distinct x) from unnest(b) x), array['listed 0 and 0, open 0, allocated 300'], '800 more: nothing owed, and the invoice is paid on its own page too');
  return next is((select array_agg(distinct x) from unnest(eq) x), array[0]::numeric[], 'aging = statement = balance = 0');
end $$;

-- ------------------------------------------------------------------ 02 supplier: an opening and an invoice
create or replace function tests.test_oit_02_supplier_opening_and_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('oit02@x.test'); c uuid := tests.tr_k(r, 'company'); od date; k uuid; d uuid; i uuid; op jsonb; p jsonb;
  tied boolean := true; lo int := 0; hi int := 0; a text[] := '{}'; b text[] := '{}';
begin
  for n in 1..60 loop
    k := tests.oit_sup(r, n);
    perform tests.as_user(tests.tr_k(r, 'user'));
    od := make_date(extract(year from (r ->> 'today')::date)::int, 1, 1);
    op := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', k, 'branch_id', r ->> 'main',
                                                            'lines', jsonb_build_array(jsonb_build_object('amount', 1000, 'due_date', od + 30))));
    perform tests.as_postgres();
    d := (select l.id from public.journal_lines l where l.company_id = c and l.entry_id = (op ->> 'entry_id')::uuid and l.party_id = k);
    i := (tests.ppay_inv(r, k, 3, 100, jsonb_build_object('invoice_date', od, 'due_date', od + 30)) ->> 'id')::uuid;
    tied := tied and tests.oit_tied('supplier', c, k);
    if d < i then lo := lo + 1; else hi := hi + 1; end if;
    p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', k, 'cash_account_id', r ->> 'box', 'amount', 500));
    a := a || format('listed %s and %s, open %s', tests.oit_owed('supplier', c, k, d), tests.oit_owed('supplier', c, k, i), tests.oit_pur_open(i));
    p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', k, 'cash_account_id', r ->> 'box', 'amount', 800));
    b := b || format('listed %s and %s, open %s, allocated %s, ledger %s', tests.oit_owed('supplier', c, k, d), tests.oit_owed('supplier', c, k, i), tests.oit_pur_open(i),
                     coalesce(trim_scale((p -> 'allocations' -> 0 ->> 'amount')::numeric), 0), trim_scale(tests.ppay_bal(c, k)));
    exit when lo > 0 and hi > 0;
  end loop;
  return next ok(tied and lo > 0 and hi > 0, 'one date and one due date, and both orders of the ids were met');
  return next is((select array_agg(distinct x) from unnest(a) x), array['listed 500 and 300, open 300'], 'a payment of 500 pays the opening: we owe 500 on it, 300 on the invoice');
  return next is((select array_agg(distinct x) from unnest(b) x), array['listed 0 and 0, open 0, allocated 300, ledger 0'], '800 more: nothing owed, and the invoice is paid on its own page too');
end $$;

-- ------------------------------------------------------------------ 03 customer: two invoices, the one posted first is the one paid first
create or replace function tests.test_oit_03_customer_two_invoices()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.n5o_new('oit03@x.test'); c uuid := tests.tr_k(r, 'company'); od date := (r ->> 'od')::date; k uuid; i uuid; j uuid;
  tied boolean := true; lo int := 0; hi int := 0; a text[] := '{}'; b text[] := '{}';
begin
  for n in 1..60 loop
    k := tests.oit_cust(r, n);
    i := tests.rcp_inv(r, k, 300, od);
    j := tests.rcp_inv(r, k, 300, od);
    tied := tied and tests.oit_tied('customer', c, k);
    if i < j then lo := lo + 1; else hi := hi + 1; end if;
    perform tests.rcp_post(r, 'user', tests.rcp_pl(r, k, 100, '{"allocations": []}'::jsonb));
    a := a || format('listed %s and %s', tests.oit_owed('customer', c, k, i), tests.oit_owed('customer', c, k, j));
    perform tests.rcp_post(r, 'user', tests.rcp_pl(r, k, 250));
    b := b || format('listed %s and %s', tests.oit_owed('customer', c, k, i), tests.oit_owed('customer', c, k, j));
    exit when lo > 0 and hi > 0;
  end loop;
  return next ok(tied and lo > 0 and hi > 0, 'one date and one due date, and both orders of the ids were met');
  return next is((select array_agg(distinct x) from unnest(a) x), array['listed 200 and 300'], '100 on account pays the invoice posted first');
  return next is((select array_agg(distinct x) from unnest(b) x), array['listed 0 and 250'], 'a receipt of 250 finishes it, then the second one');
end $$;

-- ------------------------------------------------------------------ 04 supplier: two invoices
create or replace function tests.test_oit_04_supplier_two_invoices()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('oit04@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid; i uuid; j uuid;
  tied boolean := true; lo int := 0; hi int := 0; a text[] := '{}'; b text[] := '{}';
begin
  for n in 1..60 loop
    k := tests.oit_sup(r, n);
    i := (tests.ppay_inv(r, k, 3, 100) ->> 'id')::uuid;
    j := (tests.ppay_inv(r, k, 3, 100) ->> 'id')::uuid;
    tied := tied and tests.oit_tied('supplier', c, k);
    if i < j then lo := lo + 1; else hi := hi + 1; end if;
    perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', k, 'cash_account_id', r ->> 'box', 'amount', 100, 'allocations', '[]'::jsonb));
    a := a || format('listed %s and %s', tests.oit_owed('supplier', c, k, i), tests.oit_owed('supplier', c, k, j));
    perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', k, 'cash_account_id', r ->> 'box', 'amount', 250));
    b := b || format('listed %s and %s', tests.oit_owed('supplier', c, k, i), tests.oit_owed('supplier', c, k, j));
    exit when lo > 0 and hi > 0;
  end loop;
  return next ok(tied and lo > 0 and hi > 0, 'one date and one due date, and both orders of the ids were met');
  return next is((select array_agg(distinct x) from unnest(a) x), array['listed 200 and 300'], '100 on account pays the invoice posted first');
  return next is((select array_agg(distinct x) from unnest(b) x), array['listed 0 and 250'], 'a payment of 250 finishes it, then the second one');
end $$;
