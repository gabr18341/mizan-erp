-- T7-A1 (migration 20270122000001): the seller as issued, sales and purchase documents, vouchers, the backfill and the public page
-- (ssn_00-04, ssn_06, ssn_07, ssn_09, ssn_10). Helpers: seller_snapshot/helpers.test.sql (tests.ssn_*).

-- ------------------------------------------------------------------ ssn_00 the columns, the check, the privileges, the triggers
create or replace function tests.test_ssn_00_structure()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('ssn00@x.test'); c uuid := tests.tr_k(r, 'company'); v_t text; v_names text[];
begin
  perform tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)), jsonb_build_object('customer_id', r ->> 'cc')));
  perform tests.as_postgres();
  foreach v_t in array tests.ssn_tables() loop
    return next col_type_is('public', v_t, 'seller_snapshot', 'jsonb', v_t || '.seller_snapshot is jsonb');
    return next col_is_null('public', v_t, 'seller_snapshot', '... nullable (a draft holds none)');
    return next col_hasnt_default('public', v_t, 'seller_snapshot', '... with no default');
    return next is((select count(*)::int from pg_trigger where tgrelid = ('public.' || v_t)::regclass and tgname = 'party_snapshot_seller' and not tgisinternal
                      and tgfoid = 'private.seller_snapshot_stamp()'::regprocedure and tgenabled = 'O'), 1,
                   '... written by the trigger party_snapshot_seller');
    return next is((select count(*)::int from pg_constraint where conrelid = ('public.' || v_t)::regclass and conname = v_t || '_seller_snapshot_check'), 1,
                   '... checked by ' || v_t || '_seller_snapshot_check');
    -- the BEFORE row triggers fire by name: the party snapshot first, the seller next, the guards after
    select array_agg(tgname::text collate "C" order by tgname::text collate "C") into v_names from pg_trigger
     where tgrelid = ('public.' || v_t)::regclass and not tgisinternal and (tgtype & 1) = 1 and (tgtype & 2) = 2;
    return next ok(array_position(v_names, 'party_snapshot_seller') > coalesce(array_position(v_names, 'party_snapshot'), 0)
                   and array_position(v_names, 'party_snapshot_seller') < coalesce(array_position(v_names, v_t || '_guard'), 1000),
                   '... and fires after party_snapshot and before the guard: ' || array_to_string(v_names, ','));
  end loop;
  return next ok((select (tgtype & 1) = 1 and (tgtype & 2) = 2 and (tgtype & 4) = 4 and (tgtype & 16) = 16 from pg_trigger
                   where tgrelid = 'public.sales_invoices'::regclass and tgname = 'party_snapshot_seller'), 'the trigger is BEFORE INSERT OR UPDATE');
  foreach v_t in array array['purchase_invoices', 'purchase_returns'] loop
    return next hasnt_column('public', v_t, 'seller_snapshot', v_t || ' keeps no seller (never shared, no seller printed)');
  end loop;
  -- the check: an object whose name is a string
  alter table public.sales_quotes disable trigger party_snapshot_seller;
  return next throws_ok(format($q$update public.sales_quotes set seller_snapshot = '["x"]' where company_id = %L$q$, c), '23514', null, 'a snapshot that is not an object is refused');
  return next throws_ok(format($q$update public.sales_quotes set seller_snapshot = '{"v":1}' where company_id = %L$q$, c), '23514', null, 'a snapshot without a name is refused');
  return next throws_ok(format($q$update public.sales_quotes set seller_snapshot = '{"name":1}' where company_id = %L$q$, c), '23514', null, 'a snapshot whose name is not a string is refused');
  return next lives_ok(format($q$update public.sales_quotes set seller_snapshot = '{"name":"x"}' where company_id = %L$q$, c), '... an object with a text name passes the check');
  alter table public.sales_quotes enable trigger party_snapshot_seller;
  return next ok(not has_function_privilege('authenticated', 'private.seller_snapshot_stamp()', 'execute')
                 and not has_function_privilege('anon', 'private.seller_snapshot_stamp()', 'execute')
                 and not has_function_privilege('public', 'private.seller_snapshot_stamp()', 'execute'),
                 'private.seller_snapshot_stamp() is executable by nobody but its owner');
  return next ok((select prosecdef from pg_proc where oid = 'private.seller_snapshot_stamp()'::regprocedure), '... security definer');
  return next ok((select proconfig @> array['search_path=""'] from pg_proc where oid = 'private.seller_snapshot_stamp()'::regprocedure), '... with an empty search_path');
  return next is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname ~ 'seller'), 0,
                 'no new public function (the RPC signatures are unchanged)');
  -- public_document_view: same signature and grants
  return next function_returns('public', 'public_document_view', array['text'], 'jsonb', 'public_document_view(text) returns jsonb');
  return next ok(has_function_privilege('anon', 'public.public_document_view(text)', 'execute')
                 and not has_function_privilege('authenticated', 'public.public_document_view(text)', 'execute'),
                 '... executable by anon only, as before');
end $$;

-- ------------------------------------------------------------------ ssn_01 posted before the profile was filled
create or replace function tests.test_ssn_01_posted_before_profile()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('ssn01@x.test'); c uuid := tests.tr_k(r, 'company'); v_inv uuid; t text; v_name text; s jsonb;
begin
  select name into v_name from public.companies where id = c;
  v_inv := tests.ssn_sell(r);
  s := tests.ssn_snap('sales_invoices', v_inv);
  return next is(s, jsonb_build_object('v', 1, 'name', v_name, 'legal_name', null, 'name_en', null, 'tax_number', null, 'commercial_registration', null,
                                       'address', null, 'city', null, 'country', null, 'phone', null, 'email', null),
                 'the post stamps the company as it is: its name, every other key null (an empty profile)');
  t := tests.ssn_share(r, 'user', 'sales_invoice', v_inv);
  perform tests.ssn_fill(r, jsonb_build_object('legal_name', 'شركة البائع المحدودة', 'tax_number', '300111222'));
  return next is((select tax_number from public.companies where id = c), '300111222', 'the profile is filled afterwards');
  return next is(tests.ssn_view(t) -> 'company', s - 'v',
                 'the shared invoice still names the seller as it was at the post (no legal name, no tax number)');
  return next is(tests.ssn_snap('sales_invoices', v_inv), s, '... and its stored snapshot is unchanged');
end $$;

-- ------------------------------------------------------------------ ssn_02 posted after the profile was filled, then the profile changes
create or replace function tests.test_ssn_02_profile_changes_later()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ssn02@x.test'); c uuid := tests.tr_k(r, 'company'); v_inv uuid; t text; s jsonb; x jsonb; v_ret uuid; t2 text;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_inv := tests.ssn_sell(r);
  s := tests.ssn_snap('sales_invoices', v_inv);
  return next is(s, tests.ssn_want(c), 'the post stamps the filled profile (v1, the version and the ten keys)');
  return next is(s ->> 'tax_number', '30011', '... its tax number');
  t := tests.ssn_share(r, 'user', 'sales_invoice', v_inv);
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  return next is(tests.ssn_view(t) -> 'company', s - 'v', 'after a profile change the shared invoice shows the values of the day of its post');
  return next is(tests.ssn_view(t) -> 'company' ->> 'legal_name', 'شركة البائع 11 المحدودة', '... its legal name then');
  -- the cancel keeps it
  perform tests.sinv_cancel(r, 'user', v_inv);
  return next is(tests.ssn_snap('sales_invoices', v_inv), s, 'the cancel keeps the seller snapshot');
  -- a return is stamped at its insert, with the profile of the day of the return
  v_inv := tests.ssn_sell(r);
  perform tests.ssn_fill(r, tests.ssn_profile('33'));
  v_ret := tests.ssn_return(r, v_inv);
  return next is(tests.ssn_snap('sales_returns', v_ret) ->> 'tax_number', '30033', 'a return is stamped with the profile of the day of the return');
  return next is(tests.ssn_snap('sales_invoices', v_inv) ->> 'tax_number', '30022', '... its invoice keeps the profile of its own post');
  t2 := tests.ssn_share(r, 'user', 'sales_return', v_ret);
  perform tests.ssn_fill(r, tests.ssn_profile('44'));
  return next is(tests.ssn_view(t2) -> 'company' ->> 'tax_number', '30033', '... and the shared return keeps it after another change');
  return next is(tests.ssn_set('sales_returns', v_ret, '{"name":"x"}') ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a return''s seller snapshot never changes');
end $$;

-- ------------------------------------------------------------------ ssn_03 a quote
create or replace function tests.test_ssn_03_quote()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ssn03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  v_l jsonb := jsonb_build_array(tests.sinv_l(a, 2, 25)); v_q uuid; t text; s jsonb; e jsonb; v_inv uuid;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('customer_id', r ->> 'cc'))) ->> 'id')::uuid;
  t := tests.ssn_share(r, 'user', 'sales_quote', v_q);
  return next is(tests.ssn_snap('sales_quotes', v_q), null, 'a draft quote holds no seller snapshot');
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  return next is(tests.ssn_view(t) -> 'company', tests.ssn_live(c), 'a shared draft quote shows the company as it is now (live)');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'sent'));
  s := tests.ssn_snap('sales_quotes', v_q);
  return next is(s, tests.ssn_want(c), 'a sent quote is stamped with the profile of the day it left draft');
  perform tests.ssn_fill(r, tests.ssn_profile('33'));
  return next is(tests.ssn_view(t) -> 'company', s - 'v', '... and its page keeps it after a profile change');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'valid_until', (current_date + 30)::text, 'notes', 'ملاحظة'));
  return next is(tests.ssn_snap('sales_quotes', v_q), s, 'an edit of a sent quote keeps its stamp');
  e := tests.ssn_set('sales_quotes', v_q, s || '{"name":"آخر"}');
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'no writer changes a sent quote''s seller snapshot');
  return next is(e -> 'detail' ->> 'reason', 'seller_snapshot_immutable', '... reason seller_snapshot_immutable');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'accepted'));
  return next is(tests.ssn_snap('sales_quotes', v_q), s, 'accepted: kept');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'draft'));
  return next is(tests.ssn_snap('sales_quotes', v_q), null, 'back to draft: cleared');
  return next is(tests.ssn_view(t) -> 'company' ->> 'tax_number', '30033', '... the page shows the company as it is now again');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q, 'status', 'sent'));
  s := tests.ssn_snap('sales_quotes', v_q);
  return next is(s ->> 'tax_number', '30033', 'sent again: stamped again with the profile of that day');
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_inv := public.sales_quote_to_invoice(c, v_q);
  perform tests.as_postgres();
  return next is((select status from public.sales_quotes where id = v_q), 'converted', 'the quote is converted');
  return next is(tests.ssn_snap('sales_quotes', v_q), s, '... and keeps its stamp');
  return next is(tests.ssn_snap('sales_invoices', v_inv), null, '... the invoice made from it is a draft: none until its post');
  e := tests.ssn_set('sales_quotes', v_q, s || '{"name":"آخر"}');
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a converted quote''s seller snapshot never changes');
  return next is(e -> 'detail' ->> 'reason', 'seller_snapshot_immutable', '... reason seller_snapshot_immutable');
  return next is(tests.ssn_set('sales_quotes', v_q, null) ->> 'code', 'DOCUMENT_NOT_DRAFT', '... nor is it cleared');
end $$;

-- ------------------------------------------------------------------ ssn_04 a purchase order
create or replace function tests.test_ssn_04_purchase_order()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('ssn04@x.test'); c uuid := tests.tr_k(r, 'company'); v_d uuid; v_s uuid; s jsonb; t text;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_d := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 2))) ->> 'id')::uuid;
  return next is(tests.ssn_snap('purchase_orders', v_d), null, 'a draft order holds no seller snapshot');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, v_d, null);
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_d), 'cancelled', 'an order cancelled straight from draft ...');
  return next is(tests.ssn_snap('purchase_orders', v_d), null, '... holds none (it was never sent)');
  return next is(tests.ssn_set('purchase_orders', v_d, '{"v":1,"name":"x"}') ->> 'code', 'DOCUMENT_NOT_DRAFT', '... and none may be written to it');
  v_s := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(tests.tr_k(r, 'a'), 2))) ->> 'id')::uuid;
  t := tests.ssn_share(r, 'user', 'purchase_order', v_s);
  perform tests.po_save(r, 'user', jsonb_build_object('id', v_s, 'status', 'sent'));
  s := tests.ssn_snap('purchase_orders', v_s);
  return next is(s, tests.ssn_want(c), 'a sent order is stamped with the profile of the day it was sent');
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  return next is(tests.ssn_view(t) -> 'company', s - 'v', '... its page keeps it after a profile change');
  return next is(tests.ssn_set('purchase_orders', v_s, '{"v":1,"name":"x"}') -> 'detail' ->> 'reason', 'seller_snapshot_immutable',
                 'no writer changes a sent order''s seller snapshot');
  perform tests.po_save(r, 'user', jsonb_build_object('id', v_s, 'status', 'draft'));
  return next is(tests.ssn_snap('purchase_orders', v_s), null, 'back to draft: cleared');
  return next is(tests.ssn_view(t) -> 'company', tests.ssn_live(c), '... the page shows the company as it is now');
  perform tests.po_save(r, 'user', jsonb_build_object('id', v_s, 'status', 'sent'));
  s := tests.ssn_snap('purchase_orders', v_s);
  return next is(s ->> 'tax_number', '30022', 'sent again: stamped again');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, v_s, 'لم يعد مطلوباً');
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_s), 'closed', 'a sent order is closed');
  return next is(tests.ssn_snap('purchase_orders', v_s), s, '... and keeps its stamp');
  return next is(tests.ssn_set('purchase_orders', v_s, '{"v":1,"name":"x"}') -> 'detail' ->> 'reason', 'seller_snapshot_immutable',
                 'a closed order''s seller snapshot never changes');
end $$;

-- ------------------------------------------------------------------ ssn_06 vouchers
create or replace function tests.test_ssn_06_vouchers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ssn06@x.test'); c uuid := tests.tr_k(r, 'company'); v_rcp uuid; v_exp uuid; t text; s jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  perform tests.ssn_sell(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_rcp := (public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc', 'cash_account_id', r ->> 'box',
                                                                'amount', 50, 'currency', 'SDG')) ->> 'id')::uuid;
  v_exp := (public.voucher_save_draft(c, jsonb_build_object('type', 'expense', 'cash_account_id', r ->> 'box', 'amount', 10, 'note', 'مصروف',
             'category_account_id', (select id from public.accounts where company_id = c and code = '5222'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is(tests.ssn_snap('vouchers', v_exp), null, 'a draft expense voucher holds no seller snapshot');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_post(c, v_exp);
  perform tests.as_postgres();
  s := tests.ssn_want(c);
  return next is(tests.ssn_snap('vouchers', v_rcp), s, 'a posted customer receipt is stamped');
  return next is(tests.ssn_snap('vouchers', v_exp), s, 'a posted expense voucher (no party) is stamped too');
  t := tests.ssn_share(r, 'user', 'customer_receipt', v_rcp);
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  return next is(tests.ssn_view(t) -> 'company', s - 'v', 'the shared receipt keeps the seller of the day of its post');
  return next is(tests.ssn_set('vouchers', v_rcp, '{"name":"x"}') -> 'detail' ->> 'reason', 'seller_snapshot_immutable', 'a posted receipt''s seller snapshot never changes');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, v_exp, 'خطأ');
  perform tests.as_postgres();
  return next is((select status from public.vouchers where id = v_exp), 'cancelled', 'the expense voucher is cancelled');
  return next is(tests.ssn_snap('vouchers', v_exp), s, '... and keeps its stamp');
end $$;

-- ------------------------------------------------------------------ ssn_07 the writer's value is never used
create or replace function tests.test_ssn_07_writer_value_dropped()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ssn07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_q uuid; v_new uuid := gen_random_uuid();
  v_new2 uuid := gen_random_uuid(); v_fake jsonb := '{"v":1,"name":"بائع مزور","tax_number":"000"}'; v_inv uuid; e jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), jsonb_build_object('customer_id', r ->> 'cc'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  -- a draft inserted with a made-up snapshot keeps none
  insert into public.sales_quotes
  select (jsonb_populate_record(null::public.sales_quotes, to_jsonb(q) || jsonb_build_object('id', v_new, 'number', q.number || '-X1', 'client_request_id', null,
                                                                                            'seller_snapshot', v_fake))).*
    from public.sales_quotes q where q.id = v_q;
  return next is(tests.ssn_snap('sales_quotes', v_new), null, 'a draft inserted with a made-up seller snapshot stores none');
  -- an issued document inserted with one gets the company's own
  insert into public.sales_quotes
  select (jsonb_populate_record(null::public.sales_quotes, to_jsonb(q) || jsonb_build_object('id', v_new2, 'number', q.number || '-X2', 'client_request_id', null,
                                                                                            'status', 'sent', 'seller_snapshot', v_fake))).*
    from public.sales_quotes q where q.id = v_q;
  return next is(tests.ssn_snap('sales_quotes', v_new2), tests.ssn_want(c), 'an issued document inserted with one stores the company''s row, not the writer''s');
  -- an update of a draft: accepted, the value dropped
  return next is(tests.ssn_set('sales_quotes', v_q, v_fake), null, 'an update of a draft''s seller snapshot is accepted ...');
  return next is(tests.ssn_snap('sales_quotes', v_q), null, '... but keeps no value');
  -- a direct update of a posted invoice: refused
  v_inv := tests.ssn_sell(r);
  e := tests.ssn_set('sales_invoices', v_inv, v_fake);
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a direct update of a posted invoice''s seller snapshot is refused');
  return next is(e -> 'detail' ->> 'reason', 'seller_snapshot_immutable', '... reason seller_snapshot_immutable');
  return next is(e -> 'detail' ->> 'table', 'sales_invoices', '... naming the table');
  return next is(tests.ssn_set('sales_invoices', v_inv, null) ->> 'code', 'DOCUMENT_NOT_DRAFT', '... clearing it too');
  return next is(tests.ssn_snap('sales_invoices', v_inv), tests.ssn_want(c), '... the stamp is unchanged');
end $$;

-- ------------------------------------------------------------------ ssn_09 the backfill
create or replace function tests.test_ssn_09_backfill()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('ssn09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_name text;
  v_inv uuid; v_inv2 uuid; v_draft uuid; v_ret uuid; v_q uuid; v_qd uuid; v_po uuid; v_pod uuid; v_poc uuid; v_rcp uuid; v_vd uuid;
  v_run uuid; v_rund uuid; v_runp uuid; x jsonb; v_want jsonb; v_t text; v_n int;
begin
  select name into v_name from public.companies where id = c;
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_inv := tests.ssn_sell(r);
  v_inv2 := tests.ssn_sell(r);
  v_draft := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), null, jsonb_build_object('customer_id', r ->> 'cc')));
  v_ret := tests.ssn_return(r, v_inv2);
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), jsonb_build_object('customer_id', r ->> 'cc', 'status', 'sent'))) ->> 'id')::uuid;
  v_qd := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), jsonb_build_object('customer_id', r ->> 'cc'))) ->> 'id')::uuid;
  v_po := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 3)), '{"status":"sent"}') ->> 'id')::uuid;
  v_pod := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 3))) ->> 'id')::uuid;
  v_poc := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 3))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, v_poc, null);
  v_rcp := (public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc', 'cash_account_id', r ->> 'box',
                                                                'amount', 50, 'currency', 'SDG')) ->> 'id')::uuid;
  v_vd := (public.voucher_save_draft(c, jsonb_build_object('type', 'expense', 'cash_account_id', r ->> 'box', 'amount', 10, 'note', 'مسودة',
             'category_account_id', (select id from public.accounts where company_id = c and code = '5222'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  -- the documents of before T7-A1: no seller snapshot (the migration's state before its backfill; the triggers off as in the migration).
  -- Three payroll runs inserted so: approved, paid, draft.
  foreach v_t in array tests.ssn_tables() loop
    execute format('alter table public.%I disable trigger user', v_t);
    execute format('update public.%I set seller_snapshot = null where company_id = %L', v_t, c);
  end loop;
  insert into public.payroll_runs (company_id, number, month, status, approved_at) values (c, 'PR-SSN-1', '2020-01-01', 'approved', now()) returning id into v_run;
  insert into public.payroll_runs (company_id, number, month, status, approved_at) values (c, 'PR-SSN-2', '2020-02-01', 'paid', now()) returning id into v_runp;
  insert into public.payroll_runs (company_id, number, month, status) values (c, 'PR-SSN-3', '2020-03-01', 'draft') returning id into v_rund;
  return next is(tests.ssn_count(), 0::bigint, 'before: no document of the six tables holds a seller snapshot');
  v_n := tests.ssn_backfill_rows();
  return next is(v_n, 8, 'the backfill stamps the 8 issued documents (2 invoices, a return, a sent quote, a sent order, a receipt, an approved and a paid run)');
  v_want := jsonb_build_object('v', 1, 'name', v_name, 'legal_name', null, 'name_en', null, 'tax_number', null, 'commercial_registration', null,
                               'address', null, 'city', null, 'country', null, 'phone', null, 'email', null);
  return next is(tests.ssn_snap('sales_invoices', v_inv), v_want, 'an invoice: the company''s NAME only (every other key null, the profile of today is not used)');
  return next is(tests.ssn_snap('sales_invoices', v_inv2), v_want, 'the returned invoice too');
  return next is(tests.ssn_snap('sales_returns', v_ret), v_want, 'a return');
  return next is(tests.ssn_snap('sales_quotes', v_q), v_want, 'a sent quote');
  return next is(tests.ssn_snap('purchase_orders', v_po), v_want, 'a sent order');
  return next is(tests.ssn_snap('vouchers', v_rcp), v_want, 'a posted receipt');
  return next is(tests.ssn_snap('payroll_runs', v_run), v_want, 'an approved payroll run');
  return next is(tests.ssn_snap('payroll_runs', v_runp), v_want, 'a paid payroll run');
  return next ok(tests.ssn_snap('sales_invoices', v_draft) is null and tests.ssn_snap('sales_quotes', v_qd) is null
                 and tests.ssn_snap('purchase_orders', v_pod) is null and tests.ssn_snap('purchase_orders', v_poc) is null
                 and tests.ssn_snap('vouchers', v_vd) is null and tests.ssn_snap('payroll_runs', v_rund) is null,
                 'drafts (invoice, quote, order, voucher, run) and an order cancelled straight from draft keep none');
  return next is(tests.ssn_backfill_rows(), 0, 'a second run stamps nothing');
  foreach v_t in array tests.ssn_tables() loop
    execute format('alter table public.%I enable trigger user', v_t);
  end loop;
end $$;

-- ------------------------------------------------------------------ ssn_10 the keys of `company`
create or replace function tests.test_ssn_10_company_keys()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('ssn10@x.test'); v_inv uuid; v_q uuid; v jsonb;
  k text := 'address,city,commercial_registration,country,email,legal_name,name,name_en,phone,tax_number';
begin
  v_inv := tests.ssn_sell(r);
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_invoice', v_inv));
  return next is(tests.ssn_keys(v -> 'company'), k, 'a stamped document: company has exactly the ten keys');
  return next ok(not (v -> 'company') ? 'v', '... never the version key');
  v_q := (tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 10)), jsonb_build_object('customer_id', r ->> 'cc'))) ->> 'id')::uuid;
  v := tests.ssn_view(tests.ssn_share(r, 'user', 'sales_quote', v_q));
  return next is(tests.ssn_keys(v -> 'company'), k, 'a live document (a draft quote): the same ten keys');
  return next is(tests.ssn_keys(v), 'branch,company,customer,document,lines,type', '... and the page''s own keys are unchanged');
end $$;

-- a posted purchase invoice of p_qty of A at 10 from s1 into W that receives the line p_line of the order p_order, made by the owner; its id
-- (inline, not tests.pin_*: this bundle stays small)
create or replace function tests.ssn_receive(r jsonb, p_order uuid, p_line uuid, p_qty numeric)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_id := (public.purchase_invoice_save_draft(tests.tr_k(r, 'company'), jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1',
             'order_id', p_order, 'lines', jsonb_build_array(jsonb_build_object('item_id', r ->> 'a', 'qty', p_qty, 'unit_cost', 10,
             'order_line_id', p_line)))) ->> 'id')::uuid;
  perform public.purchase_invoice_post(tests.tr_k(r, 'company'), v_id, gen_random_uuid());
  perform tests.as_postgres();
  return v_id;
end $$;

-- ------------------------------------------------------------------ ssn_11 the stamp survives the receipt of an order and the cancel of a receipt (T7-A3 carry)
create or replace function tests.test_ssn_11_order_receive_and_receipt_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('ssn11@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_po uuid; v_line uuid; s jsonb;
  v_pi2 uuid; v_rcp uuid; sr jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  v_po := (tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 10)), '{"status":"sent"}') ->> 'id')::uuid;
  s := tests.ssn_snap('purchase_orders', v_po);
  return next is(s, tests.ssn_want(c), 'a sent order is stamped');
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  perform tests.as_postgres();
  v_line := (select id from public.purchase_order_lines where order_id = v_po);
  perform tests.ssn_receive(r, v_po, v_line, 4);
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_po), 'partly_received', 'an invoice of 4 of 10: the order is partly received');
  return next is(tests.ssn_snap('purchase_orders', v_po), s, '... and keeps the stamp of the day it was sent');
  v_pi2 := tests.ssn_receive(r, v_po, v_line, 6);
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_po), 'received', 'the other 6: the order is received');
  return next is(tests.ssn_snap('purchase_orders', v_po), s, '... and keeps its stamp');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_invoice_cancel(c, v_pi2, 'خطأ في الإدخال');
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = v_po), 'partly_received', 'the cancel of the second invoice: partly received again');
  return next is(tests.ssn_snap('purchase_orders', v_po), s, '... and still the stamp of the day it was sent');
  -- a customer receipt: its cancel keeps the stamp
  perform tests.ssn_sell(r);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_rcp := (public.customer_receipt_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', r ->> 'cc', 'cash_account_id', r ->> 'box',
                                                                'amount', 50, 'currency', 'SDG')) ->> 'id')::uuid;
  perform tests.as_postgres();
  sr := tests.ssn_snap('vouchers', v_rcp);
  return next is(sr ->> 'tax_number', '30022', 'a posted receipt is stamped');
  perform tests.ssn_fill(r, tests.ssn_profile('33'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.voucher_cancel(c, v_rcp, 'خطأ');
  perform tests.as_postgres();
  return next is((select status from public.vouchers where id = v_rcp), 'cancelled', 'the receipt is cancelled');
  return next is(tests.ssn_snap('vouchers', v_rcp), sr, '... and keeps its stamp');
end $$;
