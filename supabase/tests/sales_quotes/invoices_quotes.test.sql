-- T004 Task 2: sales quotes (migration 20270112000002): sales_quote_save and sales_quote_to_invoice. A quote moves no stock and posts no entry.
-- Helpers: invoices.test.sql (tests.sinv_*).

create or replace function tests.sinv_qsave(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.sales_quote_save(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.sinv_qerr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.sales_quote_save(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

create or replace function tests.sinv_qp(r jsonb, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$ select jsonb_build_object('branch_id', r ->> 'main', 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb) $$;

-- ------------------------------------------------------------------ 15 saving quotes
create or replace function tests.test_sinv_15_quote_save()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si15@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); cc uuid := tests.tr_k(r, 'cc');
  r2 jsonb := tests.sinv_new('si15b@x.test'); o jsonb; e jsonb; v_id uuid; v_req uuid := gen_random_uuid(); v_l jsonb := jsonb_build_array(tests.sinv_l(a, 2, 25));
begin
  o := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 2, 25), tests.sinv_l(bi, 1, 40)), jsonb_build_object('customer_id', cc, 'discount', 10, 'notes', 'عرض')));
  v_id := (o ->> 'id')::uuid;
  return next matches(o ->> 'number', '^QUOTE-.+-000001$', 'a quote is numbered at creation');
  return next is(o ->> 'status', 'draft', 'draft');
  return next is((o ->> 'total')::numeric, 80::numeric, 'total = 90 - 10');
  return next is((o ->> 'discount_total')::numeric, 10::numeric, 'the discount is spread like an invoice''s');
  return next is(o ->> 'currency', 'SDG', 'the customer''s currency');
  return next is(o ->> 'quote_date', (now() at time zone 'Africa/Khartoum')::date::text, 'no date = today');
  return next is(jsonb_array_length(o -> 'lines'), 2, 'two lines');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type like 'sales%'), 0, 'no entry');
  return next is((select qty from public.stock_balances where company_id = c and item_id = a), 100::numeric, 'no stock moved');
  -- the next number
  o := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l));
  return next matches(o ->> 'number', '^QUOTE-.+-000002$', 'the next number');
  -- validation
  e := tests.sinv_qerr(r, 'user', jsonb_build_object('lines', v_l));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_id","code":"required"}]'::jsonb, 'a branch is required on create');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, '{"bogus":1}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"bogus","code":"unknown"}]'::jsonb, 'an unknown key');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, '{"status":"converted"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"status","code":"invalid"}]'::jsonb, 'converted is not settable');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, '{"status":"accepted"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"status","code":"invalid"}]'::jsonb, 'a new quote is draft or sent');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 0, 25)), jsonb_build_object('valid_until', '2000-01-01')));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"invalid"}]'::jsonb, 'the lines are validated like an invoice''s');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, '{"valid_until":"2000-01-01"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"valid_until","code":"before_quote_date"}]'::jsonb, 'valid until before the quote date');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 25, '{"batch_id":"00000000-0000-0000-0000-000000000001"}'::jsonb))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_allowed"}]'::jsonb, 'a quote has no batches');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('customer_id', r2 ->> 'cc')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"not_found"}]'::jsonb, 'a foreign customer');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r2, 'a'), 1, 25))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"not_found"}]'::jsonb, 'a foreign item');
  e := tests.sinv_qerr(r, 'user', jsonb_build_object('branch_id', r2 ->> 'main', 'lines', v_l));
  return next is(e -> 'detail' -> 'errors', '[{"field":"branch_id","code":"not_found"}]'::jsonb, 'a foreign branch');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('id', gen_random_uuid())));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown quote');
  -- permission and scope
  e := tests.sinv_qerr(r, 'cash_u', tests.sinv_qp(r, v_l));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot save a quote');
  e := tests.sinv_qerr(r, 'bm_u', tests.sinv_qp(r, v_l));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of branch B cannot quote for MAIN');
  e := tests.sinv_qerr(r, 'bm_u', tests.sinv_qp(r, v_l, jsonb_build_object('id', v_id)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor edit its quotes');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select count(*)::int from public.sales_quotes), 0, 'he does not even read them');
  perform tests.as_user(tests.tr_k(r2, 'user'));
  return next is((select count(*)::int from public.sales_quotes), 0, 'another company reads none');
  -- replay
  o := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('request_id', v_req)));
  e := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('request_id', v_req)));
  return next is(e ->> 'id', o ->> 'id', 'the same request returns the same quote');
  return next is((e ->> 'replayed')::boolean, true, '... replayed');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 3, 25)), jsonb_build_object('request_id', v_req)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'another payload under the same request: conflict');
  e := tests.sinv_qerr(r, 'mgr_u', tests.sinv_qp(r, v_l, jsonb_build_object('request_id', v_req)));
  return next is(e ->> 'code', 'DUPLICATE', 'another user: DUPLICATE');
  -- update: lines replaced as a whole, status moves, status-only updates
  o := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(bi, 3, 40)), jsonb_build_object('id', v_id, 'status', 'sent')));
  return next is(o ->> 'status', 'sent', 'draft -> sent');
  return next is((o ->> 'total')::numeric, 120::numeric, 'the lines replaced the old ones');
  return next is(o ->> 'number', (select number from public.sales_quotes where id = v_id), 'the number never changes');
  o := tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_id, 'status', 'accepted', 'notes', 'تمت الموافقة'));
  return next is(o ->> 'status', 'accepted', 'a status-only update: accepted');
  return next is((o ->> 'total')::numeric, 120::numeric, '... the lines and the total are kept');
  return next is(o ->> 'notes', 'تمت الموافقة', '... the notes changed');
  e := tests.sinv_qerr(r, 'user', jsonb_build_object('id', v_id, 'discount', 5));
  return next is(e -> 'detail' -> 'errors', '[{"field":"discount","code":"needs_lines"}]'::jsonb, 'a header change that re-prices needs the lines');
  e := tests.sinv_qerr(r, 'user', tests.sinv_qp(r, v_l, jsonb_build_object('id', v_id)));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'accepted')), 'the lines of an accepted quote are final');
  return next ok(tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_id, 'status', 'rejected')) ->> 'status' = 'rejected', 'an accepted quote can still be marked rejected');
end $$;

-- ------------------------------------------------------------------ 16 quote to invoice
create or replace function tests.test_sinv_16_quote_to_invoice()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('si16@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); cc uuid := tests.tr_k(r, 'cc');
  q jsonb; v_q uuid; v_i uuid; e jsonb; o jsonb; v_q2 uuid;
begin
  q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 2, 25), tests.sinv_l(bi, 1, 40)), jsonb_build_object('customer_id', cc, 'discount', 10)));
  v_q := (q ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v_i := public.sales_quote_to_invoice(c, v_q);
  perform tests.as_postgres();
  return next is((select status || ':' || number from public.sales_quotes where id = v_q), 'converted:' || (q ->> 'number'), 'the quote is converted');
  return next is((select status || ':' || customer_id || ':' || warehouse_id || ':' || quote_id || ':' || total || ':' || invoice_discount from public.sales_invoices where id = v_i),
                 'draft:' || cc || ':' || (r ->> 'w') || ':' || v_q || ':80.00:10.00', 'a DRAFT invoice in the default sales warehouse with the quote''s customer, total and discount');
  return next is((select number from public.sales_invoices where id = v_i), null, '... without a number');
  return next is((select count(*)::int from public.sales_invoice_lines where invoice_id = v_i), 2, '... with the lines');
  return next is((select sum(header_discount) from public.sales_invoice_lines where invoice_id = v_i), 10::numeric, '... and their discount shares');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type like 'sales%'), 0, 'nothing is posted by converting');
  -- a second conversion, an edit of the converted quote
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'converted')), 'a quote converts once');
  e := tests.sinv_qerr(r, 'user', jsonb_build_object('id', v_q, 'status', 'rejected'));
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', 'a converted quote is final');
  perform tests.as_postgres();
  return next throws_ok(format($q$update public.sales_quotes set total = 1 where id = %L$q$, v_q), 'P0001', 'DOCUMENT_NOT_DRAFT', '... in the table too');
  -- the draft takes its payments through a save (the lines are sent again) and posts like any other
  e := tests.sinv_perr(r, 'user', v_i);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","code":"required"}]'::jsonb, 'a converted draft has no payments yet');
  o := tests.sinv_save(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25), tests.sinv_l(bi, 1, 40)), jsonb_build_array(tests.sinv_p('cash', 80)),
                       jsonb_build_object('id', v_i, 'customer_id', cc, 'discount', 10)));
  o := tests.sinv_post(r, 'user', v_i);
  return next is(o ->> 'status', 'posted', 'the converted invoice posts');
  return next is((o ->> 'total')::numeric, 80::numeric, '... for the quote''s total');
  perform tests.as_postgres();
  return next is((select quote_id from public.sales_invoices where id = v_i), v_q, '... still linked to its quote');
  -- a rejected quote does not convert; neither does one whose customer was stopped meanwhile
  q := tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_object('customer_id', cc)));
  v_q2 := (q ->> 'id')::uuid;
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q2, 'status', 'rejected'));
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q2));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'rejected')), 'a rejected quote cannot be converted');
  perform tests.sinv_qsave(r, 'user', jsonb_build_object('id', v_q2, 'status', 'sent'));
  perform tests.as_postgres();
  update public.customers set is_active = false where id = cc;
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q2));
  return next is(e -> 'detail' -> 'errors', '[{"field":"customer_id","code":"inactive"}]'::jsonb, 'a stopped customer: customer_id/inactive');
  perform tests.as_postgres();
  update public.customers set is_active = true where id = cc;
  update public.items set is_active = false where id = a;
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q2));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"inactive"}]'::jsonb, 'a stopped item: item_id/inactive');
  -- permission, scope, tenant
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q2));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot convert');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, v_q2));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of another branch cannot');
  e := tests.inv_err(format($q$select public.sales_quote_to_invoice(%L, %L)$q$, c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown quote id');
end $$;
