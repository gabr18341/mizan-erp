-- T004 Task 2: sales invoices (migration 20270112000002): sales_invoice_save_draft / _post / _cancel, the tables sales_invoices,
-- sales_invoice_lines, sales_invoice_line_batches, document_payments. The posting path in one RPC: locks -> FEFO -> stock moves -> the
-- revenue entry and the SEPARATE cost entry -> payments -> audit. Quotes are in invoices_quotes.test.sql; payments, USD and approvals in
-- invoices_payments.test.sql; cancel, dates and cost confidentiality in invoices_cancel.test.sql.
-- Uses tests.tr_* (transfers.test.sql: the fixture of two branches, items, storekeepers, managers with PINs, a cashier), tests.stk_* / tests.ad_*
-- (stock engine, entries), tests.inv_err (catalog.test.sql), tests.dd_* (dates); every helper below is plpgsql, so the file loads before they exist.
--
-- Numbers: A1 (piece) 100 in W at cost 10; B1 (piece, carton of 12) 50 at cost 20. Prices: A1 25, B1 40 (carton 480). The USD rate is 2650.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- the fixture: tr_new + stock + customers + boxes + a USD rate + a branch manager limited to B. Claims are the owner.
create or replace function tests.sinv_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.tr_new(p_email);
  c uuid := (r ->> 'company')::uuid; o uuid := (r ->> 'user')::uuid; v_main uuid := (r ->> 'main')::uuid;
  v_cc uuid; v_cu uuid; v_bank uuid; v_usd uuid; v_bm uuid;
begin
  perform tests.tr_stock(r, 'w', 'a', 100, 10);
  perform tests.tr_stock(r, 'w', 'bi', 50, 20);
  perform tests.as_user(o);
  perform public.exchange_rate_set(c, 'USD', 2650);
  v_cc := (public.customer_upsert(c, '{"name":"عميل آجل","currency":"SDG","credit_limit":100000,"payment_terms_days":30}'::jsonb) ->> 'id')::uuid;
  v_cu := (public.customer_upsert(c, '{"name":"عميل دولاري","currency":"USD","credit_limit":1000}'::jsonb) ->> 'id')::uuid;
  v_bank := (public.cash_account_upsert(c, jsonb_build_object('kind', 'bank', 'branch_id', v_main, 'name', 'بنك الخرطوم')) ->> 'id')::uuid;
  v_usd := (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'خزينة الدولار')) ->> 'id')::uuid;
  perform tests.as_postgres();
  v_bm := tests.add_member(c, tests.create_user('bm.' || p_email), 'branch_manager', array['B']);
  update public.company_members set pin_hash = extensions.crypt('1111', extensions.gen_salt('bf')) where company_id = c and role = 'owner';
  return r || jsonb_build_object(
    'cc', v_cc, 'cu', v_cu, 'bank', v_bank, 'usdbox', v_usd,
    'cash_cust', (select id from public.customers where company_id = c and is_cash_customer),
    'box', (select id from public.cash_accounts where company_id = c and branch_id = v_main and kind = 'cash' and currency = 'SDG'),
    'bm_u', (select user_id from public.company_members where id = v_bm), 'bm_m', v_bm,
    'owner_m', (select id from public.company_members where company_id = c and role = 'owner'));
end $$;

create or replace function tests.sinv_l(p_item uuid, p_qty numeric, p_price numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'qty', p_qty, 'unit_price', p_price) || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.sinv_p(p_method text, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('method', p_method, 'amount', p_amount, 'currency', case when p_method = 'cash_usd' then 'USD' else 'SDG' end) || coalesce(p_extra, '{}'::jsonb) $$;

-- a payload: the main warehouse (branch MAIN) + the lines (+ payments, extra keys)
create or replace function tests.sinv_pl(r jsonb, p_lines jsonb, p_pay jsonb default null, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('warehouse_id', r ->> 'w', 'lines', p_lines)
         || case when p_pay is null then '{}'::jsonb else jsonb_build_object('payments', p_pay) end || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.sinv_save(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.sales_invoice_save_draft(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.sinv_draft(r jsonb, p_user text, p_payload jsonb)
returns uuid language plpgsql as $$ begin return (tests.sinv_save(r, p_user, p_payload) ->> 'id')::uuid; end $$;

create or replace function tests.sinv_serr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

create or replace function tests.sinv_post(r jsonb, p_user text, p_id uuid, p_approval jsonb default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.sales_invoice_post(tests.tr_k(r, 'company'), p_id, p_approval);
end $$;

create or replace function tests.sinv_perr(r jsonb, p_user text, p_id uuid, p_approval jsonb default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.sales_invoice_post(%L, %L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_id, p_approval));
end $$;

create or replace function tests.sinv_cancel(r jsonb, p_user text, p_id uuid, p_reason text default 'سبب')
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.sales_invoice_cancel(tests.tr_k(r, 'company'), p_id, p_reason);
end $$;

create or replace function tests.sinv_cerr(r jsonb, p_user text, p_id uuid, p_reason text default 'سبب')
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.sales_invoice_cancel(%L, %L, %L)$q$, tests.tr_k(r, 'company'), p_id, p_reason));
end $$;

-- a draft saved by the owner and posted by him; returns the post result. No payments given = the whole total (qty x price, no tax) in cash.
create or replace function tests.sinv_sell(r jsonb, p_lines jsonb, p_pay jsonb default null, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare
  v_pay jsonb := coalesce(p_pay, jsonb_build_array(tests.sinv_p('cash', (select sum((l ->> 'qty')::numeric * (l ->> 'unit_price')::numeric) from jsonb_array_elements(p_lines) l))));
  v_id uuid := tests.sinv_draft(r, 'user', tests.sinv_pl(r, p_lines, v_pay, p_extra));
begin
  return tests.sinv_post(r, 'user', v_id);
end $$;

-- the lines of an entry as text: [label:D|C:base ...] sorted; label = the system key, else 'usd' for a dollar account, else the code
create or replace function tests.sinv_lines(p_entry uuid)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(string_agg(x.t, ' ' order by x.t collate "C"), '') from (
            select coalesce(a.system_key, case when a.currency = 'USD' then 'usd' else a.code end) || ':' || case when l.debit > 0 then 'D' else 'C' end || ':'
                   || trim(trailing '.' from trim(trailing '0' from (l.debit + l.credit)::text)) as t
              from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.entry_id = p_entry) x);
end $$;

create or replace function tests.sinv_entry(p_company uuid, p_doc uuid, p_source text default 'sales_invoice')
returns uuid language plpgsql as $$ begin return tests.ad_entry(p_company, p_doc, p_source); end $$;

create or replace function tests.sinv_status(p_id uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select status into v from public.sales_invoices where id = p_id;
  return v;
end $$;

-- the whole book of an entry balances in SDG
create or replace function tests.sinv_balanced(p_entry uuid)
returns boolean language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(sum(debit), 0) = coalesce(sum(credit), 0) and count(*) >= 2 from public.journal_lines where entry_id = p_entry);
end $$;

-- ------------------------------------------------------------------ 01 permissions, tables and tenant shape
create or replace function tests.sinv_itax(r jsonb, p_item text, p_tax uuid)
returns void language plpgsql as $$
begin
  perform tests.as_postgres();
  update public.items set tax_id = p_tax where company_id = tests.tr_k(r, 'company') and id = tests.tr_k(r, p_item);
  perform tests.as_user(tests.tr_k(r, 'user'));
end $$;

create or replace function tests.test_sinv_01_permissions_and_shape()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si01@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; v_d uuid;
  v_pl jsonb := tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 25)));
begin
  e := tests.sinv_serr(r, 'cash_u', v_pl);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'sales.invoice.create')), 'a cashier cannot save a back-office invoice');
  e := tests.sinv_serr(r, 'km_u', v_pl);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a storekeeper cannot');
  v_d := tests.sinv_draft(r, 'mgr_u', v_pl);
  return next ok(v_d is not null, 'a branch manager can');
  e := tests.sinv_perr(r, 'cash_u', v_d);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'sales.invoice.post')), 'a cashier cannot post');
  e := tests.sinv_cerr(r, 'km_u', v_d);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'sales.invoice.cancel')), 'nor cancel');
  perform tests.as_anon();
  return next throws_ok(format($q$select public.sales_invoice_save_draft(%L, '{}')$q$, c), '42501', null, 'anon cannot execute the save');
  return next throws_ok(format($q$select public.sales_invoice_post(%L, %L, null)$q$, c, v_d), '42501', null, 'anon cannot execute the post');
  perform tests.as_postgres();
  perform tests.as_user(tests.create_user('si01s@x.test'));
  e := tests.inv_err(format($q$select public.sales_invoice_save_draft(%L, %L::jsonb)$q$, c, v_pl));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger is not a member');
  perform tests.as_postgres();
  return next is((select string_agg(role_code, ',' order by role_code collate "C") from public.role_permissions where permission = 'sales.invoice.create'), 'branch_manager,owner',
                 'sales.invoice.create: owner and branch manager only (no new permission is added by this task)');
  return next is((select count(*)::int from public.sales_invoices where company_id = c), 1, 'one draft exists');
  return next is((select status || ':' || coalesce(number, '-') from public.sales_invoices where id = v_d), 'draft:-', 'a draft has no number (numbers are taken at post, gapless)');
  perform tests.as_user((r ->> 'user')::uuid);
  return next throws_ok(format($q$insert into public.sales_invoices (company_id, branch_id, warehouse_id, customer_id, currency) values (%L, %L, %L, %L, 'SDG')$q$,
                         c, r ->> 'main', r ->> 'w', r ->> 'cash_cust'), '42501', null, 'no direct write for the API roles');
end $$;

-- ------------------------------------------------------------------ 02 saving a draft: shape, totals, replay, update, defaults
create or replace function tests.test_sinv_02_save_draft()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  o jsonb; e jsonb; v_id uuid; v_req uuid := gen_random_uuid(); v_l jsonb := jsonb_build_array(tests.sinv_l(a, 2, 25));
  v_bal numeric;
begin
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25), tests.sinv_l(bi, 1, 40.5)), null, jsonb_build_object('notes', ' ملاحظة ')));
  v_id := (o ->> 'id')::uuid;
  return next is(o ->> 'status', 'draft', 'a new draft');
  return next is(o -> 'number', 'null'::jsonb, 'no number before the post');
  return next is((o ->> 'subtotal')::numeric, 90.5::numeric, 'subtotal = 50 + 40.5');
  return next is((o ->> 'total')::numeric, 90.5::numeric, 'total = the subtotal (no tax, no discount)');
  return next is((o ->> 'discount_total')::numeric, 0::numeric, 'no discount');
  return next is((o ->> 'currency'), 'SDG', 'the cash customer is an SDG customer');
  return next is((o ->> 'customer_id')::uuid, tests.tr_k(r, 'cash_cust'), 'no customer = the cash customer');
  return next is((o ->> 'branch_id')::uuid, tests.tr_k(r, 'main'), 'the branch is the warehouse''s');
  return next is((o ->> 'exchange_rate')::numeric, 1::numeric, 'SDG: rate 1');
  return next is(o ->> 'notes', 'ملاحظة', 'notes are trimmed');
  return next is((o ->> 'created')::boolean, true, 'created');
  return next is(jsonb_array_length(o -> 'lines'), 2, 'two lines');
  return next is((o -> 'lines' -> 1 ->> 'line_total')::numeric, 40.5::numeric, 'the line total');
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where company_id = c and item_id = a and warehouse_id = (r ->> 'w')::uuid), 100::numeric, 'a draft moves no stock');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'sales_invoice'), 0, '... and posts no entry');

  -- defaults: a branch alone = the branch's default sales warehouse
  o := tests.sinv_save(r, 'user', jsonb_build_object('branch_id', r ->> 'main', 'lines', v_l));
  return next is((o ->> 'warehouse_id')::uuid, (r ->> 'w')::uuid, 'branch_id alone = its default sales warehouse');
  e := tests.sinv_serr(r, 'user', jsonb_build_object('lines', v_l));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'required')), 'no warehouse and no branch');
  e := tests.sinv_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'branch_id', r ->> 'b', 'lines', v_l));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'branch_id', 'code', 'mismatch')), 'a branch that is not the warehouse''s');

  -- payload shape
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, null, '{"bogus":1}'::jsonb));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'bogus', 'code', 'unknown')), 'an unknown key');
  e := tests.sinv_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'lines', '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'invalid')), 'no lines');
  e := tests.sinv_serr(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'lines', (select jsonb_agg(tests.sinv_l(a, 1, 1)) from generate_series(1, 201))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'too_many_lines', '201 lines');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 0, 25), tests.sinv_l(a, 1, -1), tests.sinv_l(a, 1, 25, '{"discount":99}'::jsonb))));
  return next is(e -> 'detail' -> 'errors',
    '[{"line":1,"field":"qty","code":"invalid"},{"line":2,"field":"unit_price","code":"invalid"},{"line":3,"field":"discount","code":"exceeds"}]'::jsonb, 'every bad line is reported');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(jsonb_build_object('item_id', a, 'qty', 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_price","code":"required"}]'::jsonb, 'a price is required');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, null, '{"invoice_date":"2999-01-01"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_date","code":"future"}]'::jsonb, 'a future date');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, null, '{"discount":"x"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"discount","code":"invalid"}]'::jsonb, 'a bad invoice discount');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, null, '{"discount":51}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"discount","code":"exceeds"}]'::jsonb, 'an invoice discount above the lines');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, null, jsonb_build_object('currency', 'USD')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"currency","code":"mismatch"}]'::jsonb, 'currency is the customer''s');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(jsonb_build_object('method', 'cheque', 'amount', 5, 'currency', 'SDG'), jsonb_build_object('method', 'cash', 'amount', 0, 'currency', 'SDG'))));
  return next is(e -> 'detail' -> 'errors',
    '[{"field":"payments","line":1,"code":"method_invalid"},{"field":"payments","line":2,"code":"amount_invalid"}]'::jsonb, 'the payment shape is checked at save');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, jsonb_build_array(tests.sinv_p('bank', 50, jsonb_build_object('attachment_path', gen_random_uuid()::text || '/x.pdf')))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"attachment_invalid"}]'::jsonb, 'an attachment of another company folder');

  -- replay by request_id
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, v_l, null, jsonb_build_object('request_id', v_req)));
  return next is((o ->> 'created')::boolean, true, 'the first request creates');
  e := tests.sinv_save(r, 'user', tests.sinv_pl(r, v_l, null, jsonb_build_object('request_id', v_req)));
  return next is((e ->> 'id'), (o ->> 'id'), 'the same request returns the same draft');
  return next is((e ->> 'replayed')::boolean, true, '... marked replayed');
  return next is((select count(*)::int from public.sales_invoices where company_id = c and client_request_id = v_req), 1, '... and nothing is created twice');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 3, 25)), null, jsonb_build_object('request_id', v_req)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same id with another payload is a conflict');
  e := tests.sinv_serr(r, 'mgr_u', tests.sinv_pl(r, v_l, null, jsonb_build_object('request_id', v_req)));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'another user cannot reuse the id');

  -- update: the draft is replaced as a whole
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 40)), null, jsonb_build_object('id', v_id)));
  return next is((o ->> 'id')::uuid, v_id, 'an update keeps the id');
  return next is((o ->> 'created')::boolean, false, '... not created');
  return next is(jsonb_array_length(o -> 'lines'), 1, '... the lines are replaced');
  return next is((o ->> 'total')::numeric, 80::numeric, '... and the total follows');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoice_lines where invoice_id = v_id), 1, 'one stored line');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, v_l, null, jsonb_build_object('id', gen_random_uuid())));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown id');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'sales_invoice_save_draft'), 4, 'every save is audited');
end $$;

-- ------------------------------------------------------------------ 03 the arithmetic: line discount, invoice discount spread, tax exclusive / inclusive
create or replace function tests.test_sinv_03_arithmetic()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  v_tx uuid; v_ti uuid; o jsonb; e jsonb; r2 jsonb := tests.sinv_new('si03b@x.test');
  v_u2 uuid; v_t2 uuid; v_i2 uuid;
begin
  perform tests.as_user(tests.tr_k(r2, 'user'));
  v_t2 := (public.tax_upsert(tests.tr_k(r2, 'company'), '{"name_ar":"ضريبة أخرى","rate":5}'::jsonb) ->> 'id')::uuid;
  v_i2 := tests.sinv_draft(r2, 'user', tests.sinv_pl(r2, jsonb_build_array(tests.sinv_l(tests.tr_k(r2, 'a'), 1, 10))));
  perform tests.as_postgres();
  v_u2 := (select id from public.item_units where company_id = (r2 ->> 'company')::uuid limit 1);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_tx := (public.tax_upsert(c, '{"name_ar":"ضريبة 15","rate":15,"is_inclusive":false}'::jsonb) ->> 'id')::uuid;
  v_ti := (public.tax_upsert(c, '{"name_ar":"ضريبة شاملة","rate":15,"is_inclusive":true}'::jsonb) ->> 'id')::uuid;
  -- a line discount (an amount)
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25, '{"discount":5}'::jsonb))));
  return next is((o -> 'lines' -> 0 ->> 'net')::numeric, 45::numeric, 'gross 50 - discount 5 = net 45');
  return next is((o ->> 'discount_total')::numeric, 5::numeric, 'discount_total = 5');
  return next is((o ->> 'subtotal')::numeric, 50::numeric, 'subtotal is the gross');
  -- the invoice discount is spread in cents by the largest remainder: 1.00 over 10 and 20 = 0.33 + 0.67
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10), tests.sinv_l(bi, 1, 20)), null, '{"discount":1}'::jsonb));
  return next is((o -> 'lines' -> 0 ->> 'header_discount')::numeric, 0.33::numeric, 'the smaller line takes 0.33');
  return next is((o -> 'lines' -> 1 ->> 'header_discount')::numeric, 0.67::numeric, 'the larger line takes 0.67 (largest remainder)');
  return next is((o ->> 'total')::numeric, 29::numeric, 'total = 30 - 1');
  return next is((o ->> 'discount_total')::numeric, 1::numeric, 'discount_total = the invoice discount');
  -- three equal lines share 1.00: 0.34 + 0.33 + 0.33, the first by line order
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10), tests.sinv_l(a, 1, 10), tests.sinv_l(a, 1, 10)), null, '{"discount":1}'::jsonb));
  return next is((select string_agg(x ->> 'header_discount', ',' order by (x ->> 'line_no')::int) from jsonb_array_elements(o -> 'lines') x), '0.34,0.33,0.33', 'ties: the first line takes the extra cent');
  return next is((select sum((x ->> 'header_discount')::numeric) from jsonb_array_elements(o -> 'lines') x), 1::numeric, 'the shares add up to the discount');
  -- exclusive tax is added, inclusive tax is inside (the line's tax is the ITEM's tax: set on the item, the line may repeat it)
  perform tests.sinv_itax(r, 'a', v_tx);
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 3, 10, jsonb_build_object('tax_id', v_tx)))));
  return next is((o ->> 'tax_total')::numeric, 4.5::numeric, '15% of 30 = 4.50');
  return next is((o ->> 'total')::numeric, 34.5::numeric, 'exclusive: total = 30 + 4.50');
  perform tests.sinv_itax(r, 'a', v_ti);
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 115, jsonb_build_object('tax_id', v_ti)))));
  return next is((o -> 'lines' -> 0 ->> 'net')::numeric, 100::numeric, 'inclusive: net = 100');
  return next is((o ->> 'tax_total')::numeric, 15::numeric, '... tax 15');
  return next is((o ->> 'total')::numeric, 115::numeric, '... total 115');
  -- tax is computed on the amount after discounts
  perform tests.sinv_itax(r, 'a', v_tx);
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 10, jsonb_build_object('tax_id', v_tx, 'discount', 10))), null, '{"discount":10}'::jsonb));
  return next is((o ->> 'tax_total')::numeric, 3::numeric, '15% of (40 - 10 - 10) = 3');
  return next is((o ->> 'total')::numeric, 23::numeric, 'total = 20 + 3');
  -- an item with no tax: absent or json null = no tax; any other tax (unknown, another company's) is not the item's tax (ruling S22)
  perform tests.sinv_itax(r, 'a', null);
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10, '{"tax_id":null}'::jsonb))));
  return next is((o ->> 'tax_total')::numeric, 0::numeric, 'tax_id null on an item without tax = no tax');
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10, jsonb_build_object('tax_id', gen_random_uuid())))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"tax_id","code":"not_item_tax","tax_id":null}]'::jsonb, 'an unknown tax is not the item''s');
  -- a stopped tax of the item is inactive
  perform tests.sinv_itax(r, 'a', v_tx);
  perform public.tax_upsert(c, jsonb_build_object('id', v_tx, 'is_active', false));
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'tax_id', 'code', 'item_tax_inactive', 'tax_id', v_tx)), 'a stopped tax of the item: item_tax_inactive {tax_id}');
  perform tests.sinv_itax(r, 'a', null);
  -- the unit factor: a carton of 12
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(bi, 2, 480, jsonb_build_object('item_unit_id',
         (select id from public.item_units where company_id = c and item_id = bi and factor = 12))))));
  return next is((o -> 'lines' -> 0 ->> 'base_qty')::numeric, 24::numeric, '2 cartons = 24 pieces');
  return next is((o ->> 'total')::numeric, 960::numeric, '... priced per carton');
  -- tenant isolation of every id in the payload: the ids of ANOTHER company are simply not found
  begin
    perform tests.as_user(tests.tr_k(r, 'user'));
    e := tests.sinv_serr(r, 'user', jsonb_build_object('warehouse_id', r2 ->> 'w', 'lines', jsonb_build_array(tests.sinv_l(a, 1, 10))));
    return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'a foreign warehouse');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), null, jsonb_build_object('customer_id', r2 ->> 'cc')));
    return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"not_found"}]'::jsonb, 'a foreign customer');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r2, 'a'), 1, 10))));
    return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"not_found"}]'::jsonb, 'a foreign item');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10, jsonb_build_object('item_unit_id', v_u2)))));
    return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_unit_id","code":"not_found"}]'::jsonb, 'a foreign item unit');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10, jsonb_build_object('tax_id', v_t2)))));
    return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"tax_id","code":"not_item_tax","tax_id":null}]'::jsonb, 'a foreign tax is not the item''s');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), null, jsonb_build_object('price_list_id', gen_random_uuid())));
    return next is(e -> 'detail' -> 'errors', '[{"field":"price_list_id","code":"not_found"}]'::jsonb, 'an unknown price list');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), jsonb_build_array(tests.sinv_p('cash', 10, jsonb_build_object('cash_account_id', r2 ->> 'box')))));
    return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_not_found"}]'::jsonb, 'a foreign cash account');
    e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 10)), null, jsonb_build_object('id', v_i2)));
    return next is(e ->> 'code', 'NOT_FOUND', 'a foreign invoice id');
  end;
end $$;

-- ------------------------------------------------------------------ 04 the first cash invoice: stock, entries, number, the double post
create or replace function tests.test_sinv_04_post_cash()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  v_id uuid; o jsonb; e jsonb; v_e uuid; v_c uuid; v_inv uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25), tests.sinv_l(bi, 1, 40)), jsonb_build_array(tests.sinv_p('cash', 140))));
  o := tests.sinv_post(r, 'user', v_id);
  return next is(o ->> 'status', 'posted', 'posted');
  return next matches(o ->> 'number', '^INV-.+-000001$', 'the number INV-<branch>-000001 is taken at post');
  return next is((o ->> 'total')::numeric, 140::numeric, 'total 140');
  return next is((o ->> 'paid_amount')::numeric, 140::numeric, 'paid in full');
  return next is((o ->> 'balance_due')::numeric, 0::numeric, 'nothing due');
  return next is((o ->> 'exchange_rate')::numeric, 1::numeric, 'SDG: rate 1');
  return next is((o ->> 'total_base')::numeric, 140::numeric, 'total_base = total');
  return next is(o ->> 'invoice_date', (select to_char((now() at time zone 'Africa/Khartoum')::date, 'YYYY-MM-DD')), 'no date = today');
  return next is(jsonb_array_length(o -> 'payments'), 1, 'one payment row');
  return next is(o -> 'payments' -> 0 ->> 'method', 'cash', '... cash');
  return next is(o -> 'warnings', '[]'::jsonb, 'no warnings');
  perform tests.as_postgres();
  -- the stock left: A1 100 -> 96, B1 50 -> 49
  return next is((select qty from public.stock_balances where company_id = c and item_id = a and warehouse_id = w), 96::numeric, 'A1: 100 - 4');
  return next is((select qty from public.stock_balances where company_id = c and item_id = bi and warehouse_id = w), 49::numeric, 'B1: 50 - 1');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_type = 'sales_invoice' and source_id = v_id and move_type = 'sale'), 2, 'one sale move per stock line');
  -- the two entries
  v_e := tests.sinv_entry(c, v_id);
  v_c := tests.sinv_entry(c, v_id, 'sales_invoice_cogs');
  return next is(tests.sinv_lines(v_e), 'cash:D:140 sales:C:140', 'the revenue entry: Dr cash 140 / Cr sales 140');
  return next is(tests.sinv_lines(v_c), 'cogs:D:60 inventory:C:60', 'the cost entry: Dr cogs 60 / Cr inventory 60 (4 x 10 + 1 x 20)');
  return next is((o ->> 'journal_entry_id')::uuid, v_e, 'the result names the revenue entry');
  return next is((select journal_entry_id from public.sales_invoices where id = v_id), v_e, '... as stored');
  return next is((select cogs_entry_id from public.sales_invoices where id = v_id), v_c, 'the cost entry is stored apart');
  return next is(tests.sinv_balanced(v_e) and tests.sinv_balanced(v_c), true, 'both entries balance');
  return next is((select entry_date from public.journal_entries where id = v_e), (now() at time zone 'Africa/Khartoum')::date, 'dated today');
  return next is((select description from public.journal_entries where id = v_e), 'فاتورة مبيعات ' || (o ->> 'number'), 'the description carries the number');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e and branch_id <> (r ->> 'main')::uuid), 0, 'every line is on the invoice branch');
  return next is((select status || ':' || posted_by::text from public.sales_invoices where id = v_id), 'posted:' || (r ->> 'user'), 'posted_by is the caller');
  return next is((select draft_payments from public.sales_invoices where id = v_id), null::jsonb, 'the draft payments are gone');
  return next is((select count(*)::int from public.document_payments where document_id = v_id and document_type = 'sales_invoice'), 1, 'the payment is a row');
  return next is((select method || ':' || amount || ':' || rate || ':' || amount_base from public.document_payments where document_id = v_id), 'cash:140.00:1.00000000:140.00', '... with its base amount');
  return next is((select count(*)::int from audit.log where company_id = c and action = 'sales_invoice_post' and record_id = v_id), 1, 'the post is audited');

  -- the second post
  e := tests.sinv_perr(r, 'user', v_id);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'a double post is DOCUMENT_NOT_DRAFT');
  perform tests.as_postgres();
  return next is((select qty from public.stock_balances where company_id = c and item_id = a and warehouse_id = w), 96::numeric, '... and moves nothing');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type like 'sales_invoice%'), 2, '... and posts nothing');
  -- a posted invoice is not editable
  e := tests.sinv_serr(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 1)), null, jsonb_build_object('id', v_id)));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'a posted invoice cannot be saved over');
  -- the next number
  v_inv := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next matches(tests.sinv_post(r, 'user', v_inv) ->> 'number', '^INV-.+-000002$', 'the next invoice is 000002');
  -- a draft consumed no number: another draft left unposted, then posting skips nothing
  perform tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25))));
  v_inv := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  return next matches(tests.sinv_post(r, 'user', v_inv) ->> 'number', '^INV-.+-000003$', 'drafts take no number: no gap');
  -- the table guards: a posted invoice and its lines and payments never change (the owner is a member; even postgres-level writes are refused by the guards)
  perform tests.as_postgres();
  return next throws_ok(format($q$update public.sales_invoices set total = 1 where id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted invoice cannot be edited');
  return next throws_ok(format($q$delete from public.sales_invoices where id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', '... or deleted');
  return next throws_ok(format($q$update public.sales_invoice_lines set qty = 9 where invoice_id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'its lines cannot be edited');
  return next throws_ok(format($q$delete from public.document_payments where document_id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'its payments cannot be deleted');
  return next throws_ok(format($q$update public.document_payments set amount = 1 where document_id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', '... or edited');
end $$;
