-- M7 (migration 20270121000007): the party snapshot of a document (بيانات العميل / المورد كما كانت يوم إصدار المستند).
-- party_snapshot jsonb on sales_invoices, sales_returns, sales_quotes, purchase_invoices, purchase_returns, purchase_orders and vouchers
-- (a customer or supplier party), written by the trigger party_snapshot from the builders private.customer_party_snapshot /
-- private.supplier_party_snapshot when the document is issued, never from a value a writer sends, and never changed after.
--   psn_01 the columns, the check (no national ID, no bank key), the builders' and the trigger function's privileges, the triggers
--   psn_02 a sales invoice: a draft holds none, the post writes the customer as he is then (never the national ID), a later change of the
--          customer leaves it as it was, no writer may change it (also with the cancel), a value sent with a draft is dropped
--   psn_03 a sales return: written when it is posted (its insert), from the customer as he is then
--   psn_04 a quote: none while draft, written when it leaves draft, written again when a sent quote changes customer, kept by a header-only
--          save, cleared when it goes back to draft, immutable once converted
--   psn_05 a POS upload: the server builds it from its own customer row at the upload; a snapshot key in the device payload is never used
--   psn_06 a purchase invoice: none while draft, the supplier at the post (never a bank key, even with bank data), immutable (also the cancel)
--   psn_07 a purchase order: none while draft, written when sent, written again when a sent order changes supplier, frozen once received
--   psn_14 (fix round 1) a purchase order cancelled straight from draft holds none and none may be written; a sent order closed keeps its own
--   psn_08 a purchase return: written at its post
--   psn_09 vouchers: a customer receipt and a supplier payment carry their party; a voucher with no party carries none; immutable
--   psn_13 (fix round 1) an employee voucher (an advance) holds none, posted and after its cancel
--   psn_10 the backfill block (a copy, kept identical by scripts/__tests__/party-snapshot-backfill-drift.test.mjs): fills every issued document
--          without one from its party in all seven tables (invoices, returns, a quote, an order, a receipt, a payment), leaves drafts, an
--          employee's voucher and an order cancelled straight from draft, a second run updates no row
--   psn_11 read access is unchanged (RLS): another company, another branch, a cashier and purchases; no write grant
--   psn_12 public_document_view: the snapshot first (name, tax number, registration), live data for a document without one, never a national ID
-- The tests are in party_snapshot/party_snapshot.test.sql (psn_01-04, psn_12), party_snapshot_pos/pos.test.sql (psn_05),
-- party_snapshot_purchases/purchases.test.sql (psn_06-08, psn_10, psn_11, psn_14) and party_snapshot_vouchers/vouchers.test.sql (psn_09, psn_13): four
-- bundles, each under the bundle size limit. This file holds the shared helpers only.
-- Helpers: purchases_orders/orders.test.sql (tests.po_new: sinv_new + suppliers s1, s2; tests.po_new_order, tests.po_save, tests.po_l),
-- sales/invoices.test.sql (tests.sinv_*), sales/receipts.test.sql (tests.srcp_*), sales_returns (tests.sret_*), sales_quotes (tests.sinv_qsave, tests.sinv_qp),
-- purchases_returns (tests.prt_*), purchases_payments (tests.ppay_*), receivables (tests.rcp_*), pos/sync.test.sql (tests.pos_*),
-- sales/share_links.test.sql (tests.shr_*), inventory (tests.tr_k, tests.inv_err).

-- the migration's backfill statements (a copy; scripts/__tests__/party-snapshot-backfill-drift.test.mjs keeps the copy identical); returns
-- nothing (tests.psn_backfill_rows counts what it filled)
create or replace function tests.psn_run_backfill()
returns void language plpgsql as $$
begin
-- ==== BEGIN BACKFILL M7-SNAP ====
update public.sales_invoices d
   set party_snapshot = private.customer_party_snapshot(p)
  from public.customers p
 where p.company_id = d.company_id and p.id = d.customer_id and d.party_snapshot is null and d.posted_at is not null;
update public.sales_returns d
   set party_snapshot = private.customer_party_snapshot(p)
  from public.customers p
 where p.company_id = d.company_id and p.id = d.customer_id and d.party_snapshot is null;
update public.sales_quotes d
   set party_snapshot = private.customer_party_snapshot(p)
  from public.customers p
 where p.company_id = d.company_id and p.id = d.customer_id and d.party_snapshot is null and d.status <> 'draft';
update public.purchase_invoices d
   set party_snapshot = private.supplier_party_snapshot(p)
  from public.suppliers p
 where p.company_id = d.company_id and p.id = d.supplier_id and d.party_snapshot is null and d.posted_at is not null;
update public.purchase_returns d
   set party_snapshot = private.supplier_party_snapshot(p)
  from public.suppliers p
 where p.company_id = d.company_id and p.id = d.supplier_id and d.party_snapshot is null;
update public.purchase_orders d
   set party_snapshot = private.supplier_party_snapshot(p)
  from public.suppliers p
 where p.company_id = d.company_id and p.id = d.supplier_id and d.party_snapshot is null and d.status not in ('draft', 'cancelled');
update public.vouchers d
   set party_snapshot = case d.party_type when 'customer' then (select private.customer_party_snapshot(c) from public.customers c
                                                                  where c.company_id = d.company_id and c.id = d.party_id)
                                          else (select private.supplier_party_snapshot(s) from public.suppliers s
                                                 where s.company_id = d.company_id and s.id = d.party_id) end
 where d.party_snapshot is null and d.posted_at is not null and d.party_type in ('customer', 'supplier')
   and (exists (select 1 from public.customers c where d.party_type = 'customer' and c.company_id = d.company_id and c.id = d.party_id)
        or exists (select 1 from public.suppliers s where d.party_type = 'supplier' and s.company_id = d.company_id and s.id = d.party_id));
-- ==== END BACKFILL M7-SNAP ====
end $$;

-- the backfill copy, run as postgres: how many documents it gave a snapshot
create or replace function tests.psn_backfill_rows()
returns int language plpgsql as $$
declare v_before bigint; v_after bigint;
begin
  perform tests.as_postgres();
  select (select count(*) from public.sales_invoices where party_snapshot is not null) + (select count(*) from public.sales_returns where party_snapshot is not null)
         + (select count(*) from public.sales_quotes where party_snapshot is not null) + (select count(*) from public.purchase_invoices where party_snapshot is not null)
         + (select count(*) from public.purchase_returns where party_snapshot is not null) + (select count(*) from public.purchase_orders where party_snapshot is not null)
         + (select count(*) from public.vouchers where party_snapshot is not null)
    into v_before;
  perform tests.psn_run_backfill();
  select (select count(*) from public.sales_invoices where party_snapshot is not null) + (select count(*) from public.sales_returns where party_snapshot is not null)
         + (select count(*) from public.sales_quotes where party_snapshot is not null) + (select count(*) from public.purchase_invoices where party_snapshot is not null)
         + (select count(*) from public.purchase_returns where party_snapshot is not null) + (select count(*) from public.purchase_orders where party_snapshot is not null)
         + (select count(*) from public.vouchers where party_snapshot is not null)
    into v_after;
  return (v_after - v_before)::int;
end $$;

-- a stored document's snapshot (read as postgres)
create or replace function tests.psn_snap(p_table text, p_id uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_postgres();
  execute format('select party_snapshot from public.%I where id = $1', p_table) into v using p_id;
  return v;
end $$;

-- the sorted keys of a snapshot, comma separated
create or replace function tests.psn_keys(p jsonb)
returns text language sql immutable as $$ select string_agg(k, ',' order by k) from jsonb_object_keys(p) k $$;

-- an UPDATE of a document's snapshot as postgres, caught: {code, detail} or null
create or replace function tests.psn_set(p_table text, p_id uuid, p_value jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return tests.inv_err(format('update public.%I set party_snapshot = %L::jsonb where id = %L', p_table, p_value, p_id));
end $$;

-- a customer of the fixture with its legal data (created as the owner `user`), its id
create or replace function tests.psn_cust(r jsonb, p_name text, p_extra jsonb default '{}'::jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return (public.customer_upsert(tests.tr_k(r, 'company'), jsonb_build_object('name', p_name, 'currency', 'SDG', 'credit_limit', 1000000,
            'customer_type', 'company', 'tax_number', '300-111', 'commercial_registration', 'CR-77', 'national_id', 'NID-999',
            'contact_name', 'أحمد', 'phone', '0912345678', 'email', 'buyer@x.test', 'address', 'الخرطوم بحري') || coalesce(p_extra, '{}'::jsonb)) ->> 'id')::uuid;
end $$;

-- a change of a customer as the owner
create or replace function tests.psn_cust_set(r jsonb, p_id uuid, p_set jsonb)
returns void language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.customer_upsert(tests.tr_k(r, 'company'), jsonb_build_object('id', p_id) || p_set);
end $$;

-- a change of a supplier as the owner
create or replace function tests.psn_sup_set(r jsonb, p_id uuid, p_set jsonb)
returns void language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_upsert(tests.tr_k(r, 'company'), jsonb_build_object('id', p_id) || p_set);
end $$;

-- a posted sales invoice of one line for a customer, its id
create or replace function tests.psn_sell(r jsonb, p_cust uuid)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 100)),
                                                    jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', p_cust)));
  perform tests.sinv_post(r, 'user', v_id);
  return v_id;
end $$;


-- fix round 1: an employee advance (advance_create: a posted payment voucher whose party is the employee), made by the owner `user` for a new
-- employee of MAIN from the SDG box `box`; its answer {id, voucher_id, ...}
create or replace function tests.psn_advance(r jsonb, p_amount numeric default 1000)
returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v_tz text; e uuid; v jsonb;
begin
  perform tests.as_postgres();
  select timezone into v_tz from public.companies where id = c;
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := (public.employee_upsert(c, jsonb_build_object('full_name', 'موظف السلفة', 'branch_id', r ->> 'main', 'hired_on', '2020-01-01')) ->> 'id')::uuid;
  v := public.advance_create(c, jsonb_build_object('request_id', gen_random_uuid(), 'employee_id', e, 'amount', p_amount, 'installments', 1,
         'start_month', to_char(date_trunc('month', (now() at time zone v_tz)::date) + interval '1 month', 'YYYY-MM'), 'cash_account_id', r ->> 'box'));
  perform tests.as_postgres();
  return v;
end $$;
