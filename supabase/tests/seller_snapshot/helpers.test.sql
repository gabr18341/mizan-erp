-- T7-A1 (migration 20270122000001): the seller of a document as it was issued (هوية البائع كما صدر المستند).
-- seller_snapshot jsonb on sales_invoices, sales_returns, sales_quotes, purchase_orders, vouchers and payroll_runs, written by the trigger
-- party_snapshot_seller (private.seller_snapshot_stamp) from the company's row when the document is issued, never from a value a writer sends,
-- and never changed after; public_document_view reads it as `company` (without its version key), the live row when there is none.
--   ssn_00 the columns, the check, the trigger function's privileges, the six triggers and their order, purchase invoices / returns left out
--   ssn_01 an invoice posted before the profile was filled keeps the empty identity after the profile is filled
--   ssn_02 an invoice posted after the profile was filled keeps the day's values after the profile changes; a return is stamped at its insert
--   ssn_03 a quote: live while draft, stamped when sent, cleared back to draft, immutable once converted
--   ssn_04 a purchase order: none when cancelled straight from draft, stamped when sent, cleared back to draft, frozen when closed
--   ssn_05 a payroll run: stamped at its approval, the payslip of its line shows it, a later profile change leaves it
--   ssn_06 a posted customer receipt and a posted expense voucher are stamped; the shared receipt shows it
--   ssn_07 a writer's value is never used: a draft inserted with one keeps none, an issued one gets the company's; a posted invoice refuses
--   ssn_08 a POS invoice is stamped by the server from the company's row at the upload
--   ssn_09 the backfill block (a copy, kept identical by scripts/__tests__/seller-snapshot-backfill-drift.test.mjs): the name only, every
--          issued document of the six tables, never a draft; a second run updates no row
--   ssn_10 `company` of the public page has exactly the ten keys, without `v`, stamped or live
-- The tests are in seller_snapshot/seller_snapshot.test.sql (ssn_00-04, ssn_06, ssn_07, ssn_09, ssn_10), seller_snapshot_hr/payroll.test.sql
-- (ssn_05) and seller_snapshot_pos/pos.test.sql (ssn_08): three bundles, each under the bundle size limit. This file holds the shared helpers.
-- Helpers: sales/invoices.test.sql (tests.sinv_*), sales_quotes (tests.sinv_qsave, tests.sinv_qp),
-- purchases_orders/orders.test.sql (tests.po_*), pos/sync.test.sql (tests.pos_*), hr_reports/hr_reports.test.sql (tests.hrr_*),
-- inventory (tests.tr_k, tests.inv_err).

-- the migration's backfill statements (a copy; scripts/__tests__/seller-snapshot-backfill-drift.test.mjs keeps the copy identical)
create or replace function tests.ssn_run_backfill()
returns void language plpgsql as $$
begin
-- ==== BEGIN BACKFILL A1-SELLER ====
update public.sales_invoices d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.posted_at is not null;
update public.sales_returns d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null;
update public.sales_quotes d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.status <> 'draft';
update public.purchase_orders d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.status not in ('draft', 'cancelled');
update public.vouchers d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and d.posted_at is not null;
update public.payroll_runs d
   set seller_snapshot = jsonb_build_object('v', 1, 'name', c.name, 'legal_name', null, 'name_en', null, 'tax_number', null,
                                            'commercial_registration', null, 'address', null, 'city', null, 'country', null, 'phone', null, 'email', null)
  from public.companies c
 where c.id = d.company_id and d.seller_snapshot is null and (d.approved_at is not null or d.status = 'paid');
-- ==== END BACKFILL A1-SELLER ====
end $$;

-- the six tables that keep a seller snapshot
create or replace function tests.ssn_tables()
returns text[] language sql immutable as $$
  select array['sales_invoices', 'sales_returns', 'sales_quotes', 'purchase_orders', 'vouchers', 'payroll_runs'] $$;

-- how many documents of the six tables hold a seller snapshot (as postgres)
create or replace function tests.ssn_count()
returns bigint language plpgsql as $$
declare v_t text; v_n bigint; v_sum bigint := 0;
begin
  perform tests.as_postgres();
  foreach v_t in array tests.ssn_tables() loop
    execute format('select count(*) from public.%I where seller_snapshot is not null', v_t) into v_n;
    v_sum := v_sum + v_n;
  end loop;
  return v_sum;
end $$;

-- the backfill copy, run as postgres: how many documents it gave a seller snapshot
create or replace function tests.ssn_backfill_rows()
returns int language plpgsql as $$
declare v_before bigint;
begin
  v_before := tests.ssn_count();
  perform tests.ssn_run_backfill();
  return (tests.ssn_count() - v_before)::int;
end $$;

-- a stored document's seller snapshot (read as postgres)
create or replace function tests.ssn_snap(p_table text, p_id uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_postgres();
  execute format('select seller_snapshot from public.%I where id = $1', p_table) into v using p_id;
  return v;
end $$;

-- an UPDATE of a document's seller snapshot as postgres, caught: {code, detail} or null
create or replace function tests.ssn_set(p_table text, p_id uuid, p_value jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_postgres();
  return tests.inv_err(format('update public.%I set seller_snapshot = %L::jsonb where id = %L', p_table, p_value, p_id));
end $$;

-- a filled company profile (every key of company_profile_update), with a tag so two profiles differ
create or replace function tests.ssn_profile(p_tag text)
returns jsonb language sql immutable as $$
  select jsonb_build_object('legal_name', 'شركة البائع ' || p_tag || ' المحدودة', 'name_en', 'Seller ' || p_tag || ' Co. Ltd',
                            'tax_number', '300' || p_tag, 'commercial_registration', 'خ/' || p_tag || '/2020', 'address', 'شارع ' || p_tag,
                            'city', 'الخرطوم', 'country', 'السودان', 'phone', '+249 912 000 ' || p_tag, 'email', 'sales' || p_tag || '@seller.test') $$;

-- company_profile_update as the owner `user` of the fixture
create or replace function tests.ssn_fill(r jsonb, p_profile jsonb)
returns void language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.company_profile_update(tests.tr_k(r, 'company'), p_profile);
  perform tests.as_postgres();
end $$;

-- the company as the public page names it today (its live row): the ten keys
create or replace function tests.ssn_live(p_company uuid)
returns jsonb language sql stable as $$
  select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'name_en', c.name_en, 'tax_number', c.tax_number,
                            'commercial_registration', c.commercial_registration, 'address', c.address, 'city', c.city,
                            'country', c.country, 'phone', c.phone, 'email', c.email)
    from public.companies c where c.id = p_company $$;

-- a share link made by a member of the fixture (`p_user` a key of r), its token
create or replace function tests.ssn_share(r jsonb, p_user text, p_type text, p_id uuid)
returns text language plpgsql as $$
declare t text;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  t := public.share_link_create(tests.tr_k(r, 'company'), p_type, p_id);
  perform tests.as_postgres();
  return t;
end $$;

-- the public page of a token, as an anonymous visitor
create or replace function tests.ssn_view(p_token text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_anon();
  v := public.public_document_view(p_token);
  perform tests.as_postgres();
  return v;
end $$;

-- the sorted keys of an object, comma separated
create or replace function tests.ssn_keys(p jsonb)
returns text language sql immutable as $$ select string_agg(k collate "C", ',' order by k collate "C") from jsonb_object_keys(p) k $$;

-- a posted credit sales invoice of one unit of A for the fixture's credit customer `cc`, its id
create or replace function tests.ssn_sell(r jsonb)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 100)),
                                                    jsonb_build_array(tests.sinv_p('credit', 100)), jsonb_build_object('customer_id', r ->> 'cc')));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return v_id;
end $$;

-- the expected stored snapshot for a company row as it is now (v1: the version and the ten keys)
create or replace function tests.ssn_want(p_company uuid)
returns jsonb language sql stable as $$ select jsonb_build_object('v', 1) || tests.ssn_live(p_company) $$;

-- a return of the first line of a posted invoice (one unit, on credit, at its exact total), made by the owner `user`; its id
create or replace function tests.ssn_return(r jsonb, p_inv uuid)
returns uuid language plpgsql as $$
declare v_line uuid; v_pl jsonb; e jsonb; v_id uuid;
begin
  perform tests.as_postgres();
  select id into v_line from public.sales_invoice_lines where invoice_id = p_inv and line_no = 1;
  v_pl := jsonb_build_object('invoice_id', p_inv, 'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_line, 'qty', 1)));
  perform tests.as_user(tests.tr_k(r, 'user'));
  -- the exact total is reported by a refused probe (payments that do not match), as the sales return tests do
  e := tests.inv_err(format($q$select public.sales_return_post(%L, %L::jsonb, null)$q$, tests.tr_k(r, 'company'),
                            v_pl || jsonb_build_object('request_id', gen_random_uuid(), 'payments', jsonb_build_array(tests.sinv_p('credit', 0.01)))));
  v_id := (public.sales_return_post(tests.tr_k(r, 'company'), v_pl || jsonb_build_object('request_id', gen_random_uuid(), 'payments',
             jsonb_build_array(tests.sinv_p('credit', (e -> 'detail' -> 'errors' -> 0 ->> 'total')::numeric))), null) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v_id;
end $$;
