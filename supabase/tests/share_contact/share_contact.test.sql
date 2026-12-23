-- Migration 20270122000012 (T8-4): the customer's phone and address on a shared sales invoice and quote, and on nothing else.
-- Helpers: party_snapshot (tests.psn_*), share_identity (tests.sbi_*), seller_snapshot (tests.ssn_*).
create or replace function tests.test_scn_01_present_only_when_written()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('scn01@x.test'); v_cust uuid := tests.psn_cust(r, 'عميل'); v_inv uuid; v_q uuid; t text; tq text; v jsonb;
begin
  v_inv := tests.sbi_sell(r, v_cust);
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)),
           jsonb_build_object('customer_id', v_cust, 'status', 'sent'))) ->> 'id')::uuid;
  t := tests.ssn_share(r, 'user', 'sales_invoice', v_inv);
  tq := tests.ssn_share(r, 'user', 'sales_quote', v_q);
  return next is(tests.ssn_view(t) #>> '{customer,phone}', '0912345678', 'scn_01: the invoice shows his phone');
  return next is(tests.ssn_view(tq) #>> '{customer,address}', 'الخرطوم بحري', 'scn_01: the quote shows his address');
  -- his current ones, on a link made before
  perform tests.psn_cust_set(r, v_cust, '{"phone":"0999000111","address":null}');
  v := tests.ssn_view(t) -> 'customer';
  return next is(v ->> 'phone', '0999000111', 'scn_01: a phone changed since is shown as it is now');
  return next ok(not v ? 'address', 'scn_01: no address written: no key at all');
  return next is(v ->> 'tax_number', '300-111', 'scn_01: his tax number is still the one of the day it was issued');
  perform tests.psn_cust_set(r, v_cust, '{"phone":null}');
  return next is(tests.ssn_view(tq) -> 'customer', '{"name":"عميل"}'::jsonb, 'scn_01: nothing written: the quote says his name alone');
end $$;

create or replace function tests.test_scn_02_walk_in_and_other_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('scn02@x.test'); c uuid := tests.tr_k(r, 'company'); v_cust uuid := tests.psn_cust(r, 'عميل'); v_walk uuid; v_inv uuid; v jsonb; d text; i uuid;
begin
  perform tests.as_postgres();
  select id into v_walk from public.customers where company_id = c and is_cash_customer;
  update public.customers set phone = '0900000000', address = 'المحل' where id = v_walk;
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', tests.sbi_sell(r, v_walk, 'cash')));
  return next ok(not (v -> 'customer') ?| array['phone', 'address'], 'scn_02: the walk-in customer: no phone and no address, even when his row holds them');
  v_inv := tests.sbi_sell(r, v_cust);
  foreach d in array array['sales_return', 'customer_receipt', 'customer_statement'] loop
    i := case d when 'sales_return' then tests.ssn_return(r, v_inv) when 'customer_receipt' then tests.sbi_receipt(r, v_cust) else v_cust end;
    v := tests.ssn_view(tests.ssn_share(r, 'user', d, i));
    return next ok(strpos(v::text, '0912345678') = 0 and strpos(v::text, 'الخرطوم بحري') = 0, 'scn_02: a ' || d || ' says neither');
  end loop;
end $$;
