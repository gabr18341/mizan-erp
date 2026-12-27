-- Migration 20270129000001 (T014-4): cash_checked_post knows sales_invoice_cancel, and sales_invoice_cancel refuses the posted sale of a till.
--   icx_01 a cash sale whose money is spent: asked with the figures, undone whole; confirmed: cancelled once, one audit note; a lost answer is not asked again
--   icx_02 what is not asked: enough in the box, a sale all on credit, a draft; a mixed sale is asked for its cash alone
--   icx_03 a bank; dollars with the change given in pounds: the dollars leave, the pounds come back; at the invoice's own rate
--   icx_04 the function's own refusals pass through as they are, and write nothing
--   icx_05 a till's sale: refused on both ways, first of all, nothing written; the office sale beside it is cancelled; a return undoes it
--   icx_06 a till's sale cancelled before this migration reads everywhere as it did, and is final
--   icx_07 the count line's counted_at and the sale's own moves are read by who may cancel it, under the policies as they are (no count right needed); not by another branch's manager
-- Helpers: cash_negative (tests.ccp_*), sales (tests.sinv_*), pos (tests.pos_*), t12_delivery (tests.dld_*), sales_returns (tests.sret_*).

create or replace function tests.icx_arg(p_inv uuid, p_reason text default 'سُجّلت مرتين')
returns jsonb language sql immutable as $$ select jsonb_build_object('invoice_id', p_inv, 'reason', p_reason) $$;

create or replace function tests.test_icx_01_asked()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('icx01@x.test'); c uuid := (r ->> 'company')::uuid; i uuid; v jsonb; w jsonb; s text; q numeric;
begin
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 4, 25))) ->> 'id')::uuid;
  perform tests.ccp_direct(r, tests.ccp_draft(r, 'box', 70));      -- 100 came in, 70 were spent
  q := tests.sinv_bal(c, tests.tr_k(r, 'a')); s := tests.ccp_state(c);
  v := tests.ccp(r, 'mgr_u', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(v #>> '{detail,errors,0,code}', 'balance_negative', 'icx_01: 30 left, 100 to give back: asked');
  return next is(tests.ccp_figs(v), '[30, 100, -70]'::jsonb, 'icx_01: ... with what is there, the amount and what is left');
  return next is(tests.ccp_state(c), s, 'icx_01: ... nothing written');
  return next is(tests.sinv_status(i) || ' ' || tests.sinv_bal(c, tests.tr_k(r, 'a')), 'posted ' || q, 'icx_01: ... the invoice posted, the stock as it was');
  w := tests.ccp(r, 'mgr_u', 'sales_invoice_cancel', tests.icx_arg(i), tests.ccp_yes(v));
  return next is(w ->> 'status', 'cancelled', 'icx_01: confirmed: cancelled, the function''s own answer');
  return next is(tests.ccp_bal((r ->> 'box')::uuid), -70::numeric, 'icx_01: ... the money left the box it came into');
  return next is(tests.sinv_bal(c, tests.tr_k(r, 'a')), q + 4, 'icx_01: ... the goods are back');
  return next is((select jsonb_agg(new_data - array['cash_account_name'] order by id) from audit.log where company_id = c and action = 'negative_cash_confirmed' and record_id = (w ->> 'reversal_entry_id')::uuid),
    jsonb_build_array(jsonb_build_object('action', 'sales_invoice_cancel', 'cash_account_id', r -> 'box', 'currency', 'SDG', 'balance_before', 30, 'amount', 100, 'balance_after', -70,
      'source_type', 'reversal', 'source_id', tests.sinv_entry(c, i))), 'icx_01: ... one audit note on the reversal, naming this action');
  s := tests.ccp_state(c);
  v := tests.ccp(r, 'mgr_u', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(v, '{"code": "DOCUMENT_NOT_DRAFT", "detail": {"status": "cancelled"}}'::jsonb, 'icx_01: pressed again after a lost answer: cancelled already, no question');
  return next is(tests.ccp_state(c), s, 'icx_01: ... and nothing twice');
end $$;

create or replace function tests.test_icx_02_not_asked()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('icx02@x.test'); c uuid := (r ->> 'company')::uuid; a uuid := tests.tr_k(r, 'a'); i uuid; v jsonb; x jsonb := jsonb_build_object('customer_id', r ->> 'cc');
begin
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25))) ->> 'id')::uuid;
  v := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is((v ->> 'status') || ' ' || trim_scale(tests.ccp_bal((r ->> 'box')::uuid)), 'cancelled 0', 'icx_02: exactly what is in the box: not asked');
  perform tests.ccp_direct(r, tests.ccp_draft(r, 'box', 10));      -- below zero already
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('credit', 25)), x) ->> 'id')::uuid;
  v := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(v ->> 'status', 'cancelled', 'icx_02: all on credit, over a box below zero: no money moves, not asked');
  return next is(tests.sinv_party_balance(c, tests.tr_k(r, 'cc')), 0::numeric, 'icx_02: ... and he owes nothing');
  i := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  v := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(v ->> 'status', 'cancelled', 'icx_02: a draft: not asked');
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 40), tests.sinv_p('credit', 60)), x) ->> 'id')::uuid;
  v := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(tests.ccp_figs(v), '[30, 40, -10]'::jsonb, 'icx_02: 40 in cash and 60 on credit: asked for the 40');
end $$;

create or replace function tests.test_icx_03_bank_and_dollars()
returns setof text language plpgsql as $$
declare r jsonb := tests.sinv_new('icx03@x.test'); c uuid := (r ->> 'company')::uuid; a uuid := tests.tr_k(r, 'a'); i uuid; v jsonb; w jsonb;
begin
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), jsonb_build_array(tests.sinv_p('bank', 50, jsonb_build_object('cash_account_id', r ->> 'bank')))) ->> 'id')::uuid;
  perform tests.ccp_direct(r, tests.ccp_draft(r, 'bank', 50));
  v := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(jsonb_build_array(v #> '{detail,errors,0,kind}', v #> '{detail,errors,0,cash_account_id}', tests.ccp_figs(v)), jsonb_build_array('bank', r -> 'bank', '[0, 50, -50]'::jsonb), 'icx_03: paid by transfer: the bank account is asked about');
  -- 0.04 dollars at 2,650 = 106 for a sale of 100: 6 pounds of change
  perform tests.ccp_fund(r, 'box', 10);
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 1, 100)), jsonb_build_array(tests.sinv_p('cash_usd', 0.04))) ->> 'id')::uuid;
  return next is(tests.ccp_bal((r ->> 'box')::uuid), 4::numeric, 'icx_03: (the change left the pound box)');
  perform tests.ccp_direct(r, tests.ccp_draft(r, 'usdbox', 0.04));
  perform tests.as_user((r ->> 'user')::uuid); perform public.exchange_rate_set(c, 'USD', 3000); perform tests.as_postgres();
  v := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i));
  return next is(jsonb_build_array(jsonb_array_length(v #> '{detail,errors}'), v #> '{detail,errors,0,currency}', tests.ccp_figs(v)), '[1, "USD", [0, 0.04, -0.04]]'::jsonb, 'icx_03: the dollars are asked about, in dollars; the pound box, which gets its change back, is not');
  w := tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i), tests.ccp_yes(v));
  return next is(tests.ccp_bal((r ->> 'box')::uuid), 10::numeric, 'icx_03: confirmed: the change is back in the pound box');
  return next is((select sum(l.debit - l.credit) from public.journal_lines l where l.entry_id in (tests.sinv_entry(c, i), (w ->> 'reversal_entry_id')::uuid)
                    and l.account_id = (select account_id from public.cash_accounts where id = (r ->> 'usdbox')::uuid)), 0::numeric, 'icx_03: ... at the rate of the invoice, not of today');
end $$;

create or replace function tests.test_icx_04_its_own_refusals()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('icx04@x.test'); c uuid := (r ->> 'company')::uuid; a uuid := tests.tr_k(r, 'a'); i uuid; j uuid; k uuid; v jsonb; s text; x text; n uuid;
  e jsonb := '[{"field":"reason","code":"invalid"}]'; o jsonb := jsonb_build_object('customer_id', r ->> 'cc');
begin
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25))) ->> 'id')::uuid;
  k := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('credit', 100)), o) ->> 'id')::uuid;
  perform tests.srcp_post(r, 'user', tests.srcp_pl(r, tests.tr_k(r, 'cc'), 100, jsonb_build_object('allocations', jsonb_build_array(jsonb_build_object('invoice_id', k, 'amount', 100)))));
  j := (tests.dld_sell(r, '[["a", 5, 25]]') ->> 'id')::uuid;
  n := (tests.dld_note(r, 'user', tests.dld_pl(r, j, '[[1, 2]]')) ->> 'id')::uuid;
  s := tests.ccp_state(c);
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i, '   ')) #> '{detail,errors}', e, 'icx_04: no reason');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i, repeat('x', 401))) #> '{detail,errors}', e, 'icx_04: a reason over 400');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i) - 'reason') #> '{detail,errors}', '[{"field":"reason","code":"required"}]'::jsonb, 'icx_04: the key left out');
  return next is(tests.ccp(r, 'cash_u', 'sales_invoice_cancel', tests.icx_arg(i)) ->> 'code', 'INSUFFICIENT_PERMISSION', 'icx_04: a cashier');
  return next is(tests.ccp(r, 'bm_u', 'sales_invoice_cancel', tests.icx_arg(i)) ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'icx_04: another branch''s manager');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(gen_random_uuid())) ->> 'code', 'NOT_FOUND', 'icx_04: no such invoice');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(k)), '{"code":"IN_USE","detail":{"reason":"has_settlements"}}'::jsonb, 'icx_04: a receipt settles it');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(j)), '{"code":"IN_USE","detail":{"reason":"has_deliveries"}}'::jsonb, 'icx_04: some of it was delivered');
  return next is(tests.ccp_state(c), s, 'icx_04: nothing of all this left anything');
  perform tests.dld_rev(r, 'user', n);
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(j)) ->> 'status', 'cancelled', 'icx_04: its delivery note reversed: cancelled');
  perform tests.dld_ret(r, (tests.dld_sell(r, '[["a", 5, 25]]') ->> 'id')::uuid, '[[1, 5, 25]]', true);
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg((select original_invoice_id from public.sales_returns where company_id = c))), '{"code":"IN_USE","detail":{"reason":"has_returns"}}'::jsonb,
    'icx_04: «ألغِ الباقي» of all of it is a credit note');
end $$;

-- a till with an open shift and one sale of 2 A at 25: r + shift, till (the sale)
create or replace function tests.icx_till(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.pos_new(p_email); s uuid := gen_random_uuid(); p jsonb; o jsonb;
begin
  p := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 2, 25)), 50, null, jsonb_build_object('shift_client_uuid', s));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('shifts', jsonb_build_array(tests.pos_shift(r, 't1', 0, jsonb_build_object('client_uuid', s))), 'invoices', jsonb_build_array(p)));
  if tests.pos_st(o) <> 'posted posted' then raise exception 'icx_till: %', o; end if;
  perform tests.as_postgres();
  return r || jsonb_build_object('shift', s, 'till', p ->> 'client_uuid');
end $$;

create or replace function tests.test_icx_05_a_till_sale()
returns setof text language plpgsql as $$
declare r jsonb := tests.icx_till('icx05@x.test'); c uuid := (r ->> 'company')::uuid; t uuid := (r ->> 'till')::uuid; i uuid; s text; no jsonb := '{"code":"IN_USE","detail":{"reason":"pos_sale"}}'; v jsonb;
begin
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 25))) ->> 'id')::uuid;
  perform tests.as_postgres();
  s := tests.ccp_state(c);
  return next is(tests.sinv_cerr(r, 'user', t), no, 'icx_05: a till''s sale: the function itself refuses it, for the owner too');
  perform tests.as_postgres();
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(t)), no, 'icx_05: ... and so through the checked call');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(t, '')), no, 'icx_05: ... before the reason is looked at');
  return next is(tests.ccp(r, 'cash_u', 'sales_invoice_cancel', tests.icx_arg(t)) ->> 'code', 'INSUFFICIENT_PERMISSION', 'icx_05: ... but not before the permission');
  return next is(tests.ccp_state(c) || ' ' || tests.sinv_status(t), s || ' posted', 'icx_05: ... nothing written, still posted');
  return next is(tests.ccp(r, 'user', 'sales_invoice_cancel', tests.icx_arg(i)) ->> 'status', 'cancelled', 'icx_05: the office sale beside it is cancelled');
  v := tests.sret_post(r, 'user', tests.sret_pl(t, jsonb_build_array(tests.sret_l(tests.sret_lid(t), 2)), jsonb_build_array(tests.sinv_p('cash', 50))));
  return next ok(v ->> 'number' is not null, 'icx_05: a return undoes the till''s sale');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_icx_06_cancelled_before()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.icx_till('icx06@x.test'); c uuid := (r ->> 'company')::uuid; o uuid := (r ->> 'user')::uuid; t uuid := (r ->> 'till')::uuid; v jsonb;
begin
  -- the state older data may hold: the sale cancelled by the function as it was before, without its new refusal; then the function as it is
  execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if v_doc.origin = ''pos'' then', 'if false then');
  perform tests.sinv_cancel(r, 'user', t, 'خطأ قديم');
  perform tests.as_postgres();
  execute replace(pg_get_functiondef('public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure), 'if false then', 'if v_doc.origin = ''pos'' then');
  return next is((select status || ' ' || origin || ' ' || cancel_reason from public.sales_invoices where id = t), 'cancelled pos خطأ قديم', 'icx_06: (a till''s sale cancelled before)');
  return next is(tests.sinv_cerr(r, 'user', t), '{"code":"DOCUMENT_NOT_DRAFT","detail":{"status":"cancelled"}}'::jsonb, 'icx_06: cancelled again: it is cancelled already, not «a till''s sale»');
  perform tests.as_user(o);
  return next is((select count(*)::int from public.sales_invoices where id = t and reversal_entry_id is not null and cancelled_by = o), 1, 'icx_06: a member reads it, who cancelled it and its reversal');
  return next is((select open_amount::text || ' ' || allocated from public.sales_invoice_open where invoice_id = t), '0 0', 'icx_06: nothing is owed on it');
  v := public.document_view(c, 'sales_invoice', t);
  return next is(v #>> '{document,status}', 'cancelled', 'icx_06: its paper says cancelled');
  v := public.report_shift_z(c, (r ->> 'shift')::uuid);
  return next ok(v is not null and v::text not like '%"total": 50%', 'icx_06: its shift''s report opens and does not count it');
  v := public.report_stock_slips(c, jsonb_build_object('source_id', t));
  return next is((select jsonb_agg(e -> 'cancelled' order by e ->> 'cancelled') from jsonb_array_elements(v -> 'rows') e where e ->> 'source_id' = t::text), '[false, true]'::jsonb, 'icx_06: its stock slips are there: the one that left, as cancelled, and the one that came back');
  v := public.audit_log_list(c, '{"view": "operations"}'::jsonb);
  return next ok(exists (select 1 from jsonb_array_elements(v -> 'items') e where e ->> 'record_id' = t::text and e #>> '{data,reason}' = 'خطأ قديم'), 'icx_06: the audit log tells it, with its reason');
  perform tests.as_postgres();
end $$;

create or replace function tests.test_icx_07_who_reads_the_count()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('icx07@x.test'); c uuid := (r ->> 'company')::uuid; a uuid := tests.tr_k(r, 'a'); i uuid; k uuid; m text;
  q text := 'select count(*)::int from public.stock_count_lines l join public.stock_counts k on k.company_id = l.company_id and k.id = l.count_id
               join public.stock_moves m on m.company_id = l.company_id and m.item_id = l.item_id and m.warehouse_id = k.warehouse_id
              where k.company_id = %L and k.status = ''posted'' and l.item_id = %L and l.counted_at >= m.created_at and k.started_at is not null
                and m.source_type = ''sales_invoice'' and m.move_type = ''sale'' and m.source_id = %L'; n int; j uuid;
begin
  i := (tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25))) ->> 'id')::uuid;
  perform tests.as_postgres();
  k := tests.cn_start(r, 'user', 'w', jsonb_build_object('item_ids', jsonb_build_array(a), 'request_id', gen_random_uuid()));
  perform tests.cn_rec(r, 'user', k, jsonb_build_array(tests.cn_l(a, 100)));
  perform public.stock_count_submit(c, k); perform public.stock_count_post(c, k);
  perform tests.as_postgres();
  foreach m in array array['user', 'mgr_u'] loop
    perform tests.as_user(tests.tr_k(r, m));
    execute format(q, c, a, i) into n;
    perform tests.as_postgres();
    return next is(n, 1, 'icx_07: read by ' || m);
  end loop;
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  execute format(q, c, a, i) into n;
  perform tests.as_postgres();
  return next is(n, 0, 'icx_07: not by the manager of another branch');
  j := (tests.dld_sell(r, '[["a", 5, 25]]') ->> 'id')::uuid;
  return next is((select count(*)::int from public.stock_moves where source_type = 'sales_invoice' and source_id = j), 0, 'icx_07: an invoice delivered later moves no goods itself');
end $$;
