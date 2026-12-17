-- T005 Task 4 (migration 20270120000004): purchase invoices (purchase_invoice_save_draft / purchase_invoice_post / purchase_invoice_cancel).
--   pin_01 isolation: companies (RLS, RPC) and branches; who reads purchase invoices, their lines, extra costs and payment rows (q8)
--   pin_02 a branch manager whose inventory.cost.view was withdrawn: INSUFFICIENT_PERMISSION {permission:'inventory.cost.view'}, reads nothing
--   pin_03 BATCH_REQUIRED (batch number, expiry date), not_tracked, a new batch is created with its expiry date
--   pin_04 Review Focus 1: 10 x 10 USD @ 2,600 on a past date + 26,000 SDG paid in cash => unit cost 28,600; the entry
--   pin_05 a past date takes the rate of its day; an override without purchases.rate.override is refused (save and post); none = exchange_rate/missing
--   pin_06 extra costs on two lines of value 1:3 => 25% / 75%; a supplier-paid extra cost is owed to the supplier; three lines add up exactly
--   pin_07 the average after a receipt; a receipt on a negative balance (the engine's cost difference on 5111)
--   pin_08 a supplier invoice number already posted for the supplier => supplier_invoice_no/duplicate {invoice_id, number}
--   pin_09 a partial receipt of an order => partly_received, then received (ORDER_QTY_EXCEEDED warns); the order line of another supplier
--   pin_10 Review Focus 2: replay (same request => replayed, nothing written; another user => DUPLICATE; another invoice => request_id/conflict)
--   pin_11 DRAFT_NOT_OWN
--   pin_13 the O33 guard (before a count / an opening), future date, closed period
--   pin_14 an existing batch number with another expiry date => {line, field:'expiry_date', code:'batch_expiry_mismatch', existing}
--   pin_15 every write is audited
--   (pin_12 cancel, pin_16 open documents, pin_17 shortages: invoices_cancel.test.sql)
-- Helpers: purchases_orders/orders.test.sql (tests.po_new: sinv_new + suppliers `s1` SDG, `s2` USD; tests.po_new_order, tests.po_l), sales/invoices.test.sql
-- (tests.sinv_*), inventory/transfers.test.sql (tests.tr_k), inventory/catalog.test.sql (tests.inv_err), inventory/stock_engine.test.sql (tests.stk_*),
-- inventory/stock_vouchers_dates.test.sql (tests.dd_*), accounting/accounts.test.sql (tests.acc_new_company).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
create or replace function tests.pin_l(p_item uuid, p_qty numeric, p_cost numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'qty', p_qty, 'unit_cost', p_cost) || coalesce(p_extra, '{}'::jsonb) $$;

-- a payload: the main warehouse W, a supplier key, the lines (+ extra keys)
create or replace function tests.pin_pl(r jsonb, p_sup text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> p_sup, 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.pin_save(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.purchase_invoice_save_draft(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.pin_draft(r jsonb, p_user text, p_payload jsonb)
returns uuid language plpgsql as $$ begin return (tests.pin_save(r, p_user, p_payload) ->> 'id')::uuid; end $$;

create or replace function tests.pin_serr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.purchase_invoice_save_draft(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

create or replace function tests.pin_post(r jsonb, p_user text, p_id uuid, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.purchase_invoice_post(tests.tr_k(r, 'company'), p_id, coalesce(p_req, gen_random_uuid()));
end $$;

create or replace function tests.pin_perr(r jsonb, p_user text, p_id uuid, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.purchase_invoice_post(%L, %L, %L)$q$, tests.tr_k(r, 'company'), p_id, coalesce(p_req, gen_random_uuid())));
end $$;

create or replace function tests.pin_cancel(r jsonb, p_user text, p_id uuid, p_reason text default 'خطأ في الإدخال')
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.purchase_invoice_cancel(tests.tr_k(r, 'company'), p_id, p_reason);
end $$;

create or replace function tests.pin_cerr(r jsonb, p_user text, p_id uuid, p_reason text default 'خطأ في الإدخال')
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.purchase_invoice_cancel(%L, %L, %L)$q$, tests.tr_k(r, 'company'), p_id, p_reason));
end $$;

-- a posted invoice in one call: save as the owner, post
create or replace function tests.pin_posted(r jsonb, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  return tests.pin_post(r, 'user', tests.pin_draft(r, 'user', p_payload));
end $$;

-- the lines of the entry of a source as text: code:debit:credit[:currency amount] in line order
create or replace function tests.pin_entry(p_company uuid, p_type text, p_id uuid)
returns text language sql stable as $$
  select coalesce(string_agg(a.code || ':' || l.debit::numeric(20,2) || ':' || l.credit::numeric(20,2)
                             || case when l.currency <> 'SDG' then ':' || l.currency || ' ' || l.amount_currency::numeric(20,2) else '' end, ',' order by l.line_no), '')
    from public.journal_entries e
    join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where e.company_id = p_company and e.source_type = p_type and e.source_id = p_id $$;

-- the stock invariants of the task (proved after each scenario): balance = sum(moves); inventory ledger = stock value (+ the engine's other
-- invariants, tests.stk_ties); every posted or cancelled purchase invoice has exactly one purchase_invoice entry, and it balances
create or replace function tests.pin_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = p_company group by 1, 2, 3
                    except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = p_company) x), 0,
                 p_label || 'balance = sum(moves)');
  return query select * from tests.stk_ties(p_company, p_label);
  return next is((select count(*)::int from public.purchase_invoices i
                   where i.company_id = p_company and i.status <> 'draft' and i.number is not null
                     and (select count(*) from public.journal_entries e where e.company_id = p_company and e.source_type = 'purchase_invoice' and e.source_id = i.id) <> 1), 0,
                 p_label || 'every posted purchase invoice has exactly one purchase_invoice entry');
  return next is((select count(*)::int from public.journal_entries e
                   where e.company_id = p_company and e.source_type = 'purchase_invoice'
                     and (select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.company_id = p_company and l.entry_id = e.id) <> 0), 0,
                 p_label || 'every purchase invoice entry balances');
end $$;

-- ------------------------------------------------------------------ pin_01 isolation
create or replace function tests.test_pin_01_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  o jsonb := tests.acc_new_company('pin01o@x.test'); oc uuid := (o ->> 'company')::uuid; ou uuid := (o ->> 'user')::uuid;
  v_m uuid; v_b uuid; v_d uuid; p jsonb; e jsonb;
begin
  p := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 2, 30)),
         jsonb_build_object('payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 20)),
                            'extra_costs', jsonb_build_array(jsonb_build_object('amount', 10, 'paid_by', 'supplier')))));
  v_m := (p ->> 'id')::uuid;
  v_b := tests.pin_draft(r, 'user', jsonb_build_object('warehouse_id', r ->> 'wb', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.pin_l(a, 1, 5))));
  -- companies
  perform tests.as_user(ou);
  return next is((select count(*)::int from public.purchase_invoices where id in (v_m, v_b)), 0, 'the owner of another company reads none of our purchase invoices');
  return next is((select count(*)::int from public.purchase_invoice_lines where invoice_id = v_m)
                 + (select count(*)::int from public.purchase_invoice_extra_costs where invoice_id = v_m)
                 + (select count(*)::int from public.document_payments where document_id = v_m), 0, '... nor their lines, extra costs or payments');
  return next is(tests.inv_err(format($q$select public.purchase_invoice_post(%L, %L, %L)$q$, oc, v_b, gen_random_uuid())) ->> 'code', 'NOT_FOUND',
                 'he cannot post our draft through his company');
  return next is(tests.inv_err(format($q$select public.purchase_invoice_cancel(%L, %L, 'x')$q$, oc, v_m)) ->> 'code', 'NOT_FOUND', '... nor cancel our invoice');
  return next is(tests.inv_err(format($q$select public.purchase_invoice_save_draft(%L, %L::jsonb)$q$, oc, jsonb_build_object('id', v_b, 'warehouse_id', r ->> 'wb',
                   'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.pin_l(a, 1, 5))))) ->> 'code', 'NOT_FOUND', '... nor change our draft');
  return next is(tests.inv_err(format($q$select public.purchase_invoice_post(%L, %L, %L)$q$, c, v_b, gen_random_uuid())) ->> 'code', 'NOT_A_MEMBER',
                 '... nor post in our company');
  -- branches: the manager of B reads B's draft only and cannot touch MAIN
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select count(*)::int from public.purchase_invoices where company_id = c), 1, 'the manager of B reads the invoice of B only');
  return next is((select count(*)::int from public.purchase_invoice_lines where company_id = c), 1, '... and its line only');
  return next is((select count(*)::int from public.document_payments where company_id = c and document_type = 'purchase_invoice'), 0,
                 '... and no payment row of MAIN');
  e := tests.pin_perr(r, 'bm_u', v_m);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... he cannot post or replay in MAIN');
  e := tests.pin_cerr(r, 'bm_u', v_m);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor cancel the invoice of MAIN');
  e := tests.pin_serr(r, 'bm_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor buy into a warehouse of MAIN');
  e := tests.pin_serr(r, 'bm_u', jsonb_build_object('id', v_b, 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.pin_l(a, 1, 5))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor move the draft of B into MAIN');
  -- who reads purchase documents at all (q8)
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.purchase_invoices where company_id = c)
                 + (select count(*)::int from public.purchase_invoice_lines where company_id = c)
                 + (select count(*)::int from public.purchase_invoice_extra_costs where company_id = c), 0, 'a cashier reads no purchase invoice, line or extra cost');
  return next is((select count(*)::int from public.document_payments where company_id = c and document_type = 'purchase_invoice'), 0,
                 '... and no purchase payment row (the document_payments policy, q8)');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.purchase_invoices where company_id = c), 0, 'a storekeeper reads none');
  e := tests.pin_serr(r, 'cash_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5))));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.invoice.post', 'a cashier buys nothing');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select count(*)::int from public.purchase_invoices where company_id = c) || '/' ||
                 (select count(*)::int from public.document_payments where company_id = c and document_type = 'purchase_invoice') || '/' ||
                 (select count(*)::int from public.purchase_invoice_extra_costs where company_id = c), '2/2/1',
                 'the owner reads both invoices, the payment and the credit rows, and the extra cost');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.purchase_invoices where company_id = c), 2, 'an all-branch manager reads both');
  -- the sales payment rows keep their rule (a cashier still reads the payment rows of a sale)
  v_d := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25)), jsonb_build_array(tests.sinv_p('cash', 25))));
  perform tests.sinv_post(r, 'user', v_d);
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.document_payments where company_id = c and document_type = 'sales_invoice'), 1,
                 'a cashier still reads the payment rows of a sale');
  perform tests.as_anon();
  return next throws_ok($q$select * from public.purchase_invoices$q$, '42501', null, 'anon cannot read purchase invoices');
  return query select * from tests.pin_ties(c, 'pin_01: ');
end $$;

-- ------------------------------------------------------------------ pin_02 cost view withdrawn
create or replace function tests.test_pin_02_cost_view()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); v_d uuid; v_m uuid; e jsonb;
begin
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5))));
  v_m := tests.pin_draft(r, 'mgr_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5))));
  return next ok(v_m is not null, 'a branch manager buys (purchases.invoice.post and inventory.cost.view)');
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'inventory.cost.view', false);
  e := tests.pin_perr(r, 'mgr_u', v_d);
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"inventory.cost.view"}}'::jsonb,
                 'his cost view withdrawn, the manager cannot post: INSUFFICIENT_PERMISSION {permission:inventory.cost.view}');
  e := tests.pin_serr(r, 'mgr_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5))));
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"inventory.cost.view"}}'::jsonb, '... nor save a draft');
  e := tests.pin_cerr(r, 'mgr_u', v_m);
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"inventory.cost.view"}}'::jsonb, '... nor cancel his own draft');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.purchase_invoices where company_id = c)
                 + (select count(*)::int from public.purchase_invoice_lines where company_id = c), 0, '... and reads no purchase invoice or line');
  perform tests.as_postgres();
  return next is((select status from public.purchase_invoices where id = v_d), 'draft', 'nothing was posted');
end $$;

-- ------------------------------------------------------------------ pin_03 BATCH_REQUIRED
create or replace function tests.test_pin_03_batch_required()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin03@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't'); a uuid := tests.tr_k(r, 'a');
  v_d uuid; e jsonb; o jsonb; v_exp date := tests.dd_today() + 200;
begin
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5), tests.pin_l(t, 4, 50))));
  return next ok(v_d is not null, 'a draft may wait for its batch');
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e, jsonb_build_object('code', 'BATCH_REQUIRED', 'detail', jsonb_build_object('line', 2, 'item_id', t, 'field', 'batch_no')),
                 'a batch-tracked line without a batch: BATCH_REQUIRED {line, item_id, field:batch_no}');
  perform tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5), tests.pin_l(t, 4, 50, '{"batch_no":"L-1"}'::jsonb)),
                                     jsonb_build_object('id', v_d)));
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e, jsonb_build_object('code', 'BATCH_REQUIRED', 'detail', jsonb_build_object('line', 2, 'item_id', t, 'field', 'expiry_date')),
                 '... with a batch but no expiry date: BATCH_REQUIRED {field:expiry_date} (PRD 05 §8)');
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5, '{"batch_no":"X"}'::jsonb))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_no","code":"not_tracked"}]'::jsonb, 'an untracked item takes no batch: batch_no/not_tracked');
  perform tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 5),
                                     tests.pin_l(t, 4, 50, jsonb_build_object('batch_no', 'L-1', 'expiry_date', v_exp))), jsonb_build_object('id', v_d)));
  o := tests.pin_post(r, 'user', v_d);
  perform tests.as_postgres();
  return next is((select b.expiry_date from public.batches b where b.company_id = c and b.item_id = t and b.batch_no = 'L-1'), v_exp,
                 'the batch is created with its expiry date');
  return next is((select sb.qty from public.stock_balances sb join public.batches b on b.id = sb.batch_id where b.batch_no = 'L-1' and b.item_id = t), 4::numeric,
                 '... and receives the 4 units');
  return next is((o -> 'lines' -> 1 ->> 'batch_id')::uuid, (select id from public.batches where company_id = c and item_id = t and batch_no = 'L-1'),
                 'the line names the batch');
  return query select * from tests.pin_ties(c, 'pin_03: ');
end $$;

-- ------------------------------------------------------------------ pin_04 Review Focus 1: USD invoice on a past date + SDG extra costs
create or replace function tests.test_pin_04_usd_landed_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin04@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); v_p date := tests.dd_pd();
  v_d uuid; o jsonb;
begin
  perform tests.dd_cover(c, v_p - 5);
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', 2600, (v_p::timestamp + time '10:00') at time zone 'Africa/Khartoum');
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 10, 10)),
           jsonb_build_object('invoice_date', v_p, 'supplier_invoice_no', 'DXB-1',
                              'extra_costs', jsonb_build_array(jsonb_build_object('description', 'نقل وتخليص', 'amount', 26000, 'paid_by', 'cash')))));
  o := tests.pin_post(r, 'user', v_d);
  return next is((o ->> 'exchange_rate')::numeric, 2600::numeric, 'the rate of the invoice date (2,600), not today''s (2,650)');
  return next is((o -> 'lines' -> 0 ->> 'unit_cost_base')::numeric, 28600::numeric, 'unit cost = 10 x 2,600 + 26,000 / 10 = 28,600 (the SDG costs are not multiplied by the rate)');
  return next is((o -> 'lines' -> 0 ->> 'allocated_extra_cost_base')::numeric, 26000::numeric, 'the single line takes the whole 26,000');
  return next is(((o ->> 'total')::numeric, (o ->> 'total_base')::numeric, (o ->> 'balance_due')::numeric, (o ->> 'extra_costs_total')::numeric),
                 (100::numeric, 260000::numeric, 100::numeric, 26000::numeric), 'total 100 USD = 260,000 SDG; the supplier is owed 100 USD; extra costs 26,000 SDG');
  perform tests.as_postgres();
  return next is(tests.stk_avg(ci), 28600::numeric, 'the average cost is 28,600');
  return next is(tests.pin_entry(c, 'purchase_invoice', v_d), '1141:286000.00:0.00,2111:0.00:260000.00:USD 100.00,1111:0.00:26000.00',
                 'the entry: Dr inventory 286,000 / Cr suppliers 100 USD (260,000) / Cr the cash box 26,000');
  return next is((select entry_date from public.journal_entries where id = (o ->> 'entry_id')::uuid), v_p, 'the entry carries the invoice date');
  return next is((select l.party_id from public.journal_lines l join public.accounts x on x.id = l.account_id
                   where l.entry_id = (o ->> 'entry_id')::uuid and x.code = '2111'), tests.tr_k(r, 's2'), 'the suppliers line names the supplier');
  return next is((o ->> 'number') like 'PUR-%', true, 'numbered PUR-');
  return query select * from tests.pin_ties(c, 'pin_04: ');
end $$;

-- ------------------------------------------------------------------ pin_05 the rate of the date, overrides, missing rate
create or replace function tests.test_pin_05_rate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin05@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); v_p date := tests.dd_pd();
  v_d uuid; o jsonb; e jsonb;
begin
  perform tests.dd_cover(c, v_p - 5);
  insert into public.exchange_rates (company_id, currency, rate, effective_at) values (c, 'USD', 2400, (v_p::timestamp + time '09:00') at time zone 'Africa/Khartoum');
  -- a past date: the rate of that day
  o := tests.pin_posted(r, tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10)), jsonb_build_object('invoice_date', v_p)));
  return next is(((o ->> 'exchange_rate')::numeric, (o -> 'lines' -> 0 ->> 'unit_cost_base')::numeric), (2400::numeric, 24000::numeric),
                 'a past date takes the rate of its day (2,400) and costs at it');
  -- today: today's rate
  o := tests.pin_posted(r, tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  return next is((o ->> 'exchange_rate')::numeric, 2650::numeric, 'today: today''s rate (2,650)');
  -- an override needs purchases.rate.override
  e := tests.pin_serr(r, 'mgr_u', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"exchange_rate": 2700}'::jsonb));
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"purchases.rate.override"}}'::jsonb,
                 'a branch manager cannot save another rate: INSUFFICIENT_PERMISSION purchases.rate.override');
  v_d := tests.pin_draft(r, 'mgr_u', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"exchange_rate": 2650}'::jsonb));
  return next ok(v_d is not null, '... the rate of the day itself needs no right');
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"exchange_rate": 2700}'::jsonb));
  e := tests.pin_perr(r, 'mgr_u', v_d);
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"purchases.rate.override"}}'::jsonb,
                 '... nor post the owner''s draft at another rate');
  o := tests.pin_post(r, 'user', v_d);
  return next is(((o ->> 'exchange_rate')::numeric, (o ->> 'total_base')::numeric), (2700::numeric, 27000::numeric), 'the owner posts it at 2,700');
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"exchange_rate": 2700}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"exchange_rate","code":"not_allowed"}]'::jsonb, 'an SDG invoice takes no rate');
  -- the right: owner, accountant, external accountant; the owner may grant it to a role
  return next is((select string_agg(role_code, ',' order by role_code collate "C") from public.role_permissions where permission = 'purchases.rate.override'),
                 'accountant,external_accountant,owner', 'purchases.rate.override: the owner and the accountants');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'purchases.rate.override', true);
  v_d := tests.pin_draft(r, 'mgr_u', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"exchange_rate": 2710}'::jsonb));
  o := tests.pin_post(r, 'mgr_u', v_d);
  return next is((o ->> 'exchange_rate')::numeric, 2710::numeric, 'granted by the owner, the manager posts at his rate');
  -- no rate at all
  perform tests.as_postgres();
  delete from public.exchange_rates where company_id = c;
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e, '{"code":"VALIDATION_FAILED","detail":{"errors":[{"field":"exchange_rate","code":"missing"}]}}'::jsonb,
                 'no rate: exchange_rate/missing (the rate dialog)');
  return query select * from tests.pin_ties(c, 'pin_05: ');
end $$;

-- ------------------------------------------------------------------ pin_06 allocation of the extra costs
create or replace function tests.test_pin_06_allocation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin06@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci');
  o jsonb; v_ap numeric; v_d uuid; e jsonb;
begin
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 100), tests.pin_l(bi, 1, 300)),
         jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', 400, 'paid_by', 'supplier')))));
  return next is((o -> 'lines' -> 0 ->> 'allocated_extra_cost_base')::numeric || '/' || (o -> 'lines' -> 1 ->> 'allocated_extra_cost_base')::numeric, '100.00/300.00',
                 'lines worth 1:3 take 25% and 75% of the extra costs');
  return next is(((o -> 'lines' -> 0 ->> 'unit_cost_base')::numeric, (o -> 'lines' -> 1 ->> 'unit_cost_base')::numeric), (200::numeric, 600::numeric),
                 '... into their unit costs (100 + 100, 300 + 300)');
  return next is((o ->> 'balance_due')::numeric, 800::numeric, 'an extra cost put on the supplier is owed to him (400 + 400)');
  return next is(tests.pin_entry(c, 'purchase_invoice', (o ->> 'id')::uuid), '1141:800.00:0.00,2111:0.00:800.00', 'Dr inventory 800 / Cr suppliers 800');
  return next is((select string_agg(method || ':' || amount, ',' order by line_no) from public.document_payments where document_id = (o ->> 'id')::uuid),
                 'credit:800.00', 'the credit row is what the supplier is owed, the extra costs on him included (= balance_due = the suppliers line)');
  -- three lines of equal value: the allocations add up to the extra costs exactly (the last line takes the remainder)
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10), tests.pin_l(bi, 1, 10), tests.pin_l(ci, 1, 10)),
         jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', 100, 'paid_by', 'cash')))));
  return next is((select string_agg(x ->> 'allocated_extra_cost_base', '/' order by (x ->> 'line_no')::int) from jsonb_array_elements(o -> 'lines') x),
                 '33.34/33.33/33.33', 'three equal lines: 33.34 / 33.33 / 33.33 (largest remainder; a tie goes to the earlier line)');
  -- largest remainder: values 100/100/100/10 and 0.05 of extra costs => 0.02/0.02/0.01/0.00 (never a negative share)
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 100), tests.pin_l(bi, 1, 100), tests.pin_l(ci, 1, 100), tests.pin_l(a, 1, 10)),
         jsonb_build_object('extra_costs', jsonb_build_array(jsonb_build_object('amount', 0.05, 'paid_by', 'cash')))));
  return next is((select string_agg(x ->> 'allocated_extra_cost_base', '/' order by (x ->> 'line_no')::int) from jsonb_array_elements(o -> 'lines') x),
                 '0.02/0.02/0.01/0.00', '100/100/100/10 with 0.05: the largest remainders take the cents, 0.02/0.02/0.01/0.00');
  return next is((select (sum((x ->> 'allocated_extra_cost_base')::numeric), min((x ->> 'allocated_extra_cost_base')::numeric)) from jsonb_array_elements(o -> 'lines') x),
                 (0.05::numeric, 0::numeric), '... they add up to 0.05 exactly and none is negative');
  -- a trade discount lowers the cost (owner 30 Nov), never 4214
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 4, 25, '{"discount": 0.1}'::jsonb))));
  return next is(((o ->> 'total')::numeric, (o -> 'lines' -> 0 ->> 'unit_cost_base')::numeric), (90::numeric, 22.5::numeric),
                 'a 10% trade discount: total 90, unit cost 22.5');
  return next is(tests.pin_entry(c, 'purchase_invoice', (o ->> 'id')::uuid), '1141:90.00:0.00,2111:0.00:90.00', '... and no discount account in the entry');
  -- a cash payment: the box pays its part, the supplier is owed the rest
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 2, 50)),
         jsonb_build_object('payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 30)))));
  return next is(((o ->> 'paid_amount')::numeric, (o ->> 'balance_due')::numeric), (30::numeric, 70::numeric), 'paid 30 in cash, 70 owed');
  return next is(tests.pin_entry(c, 'purchase_invoice', (o ->> 'id')::uuid), '1141:100.00:0.00,2111:0.00:70.00,1111:0.00:30.00', 'Dr inventory 100 / Cr suppliers 70 / Cr cash 30');
  return next is((select string_agg(method || ':' || amount, ',' order by line_no) from public.document_payments where document_id = (o ->> 'id')::uuid),
                 'cash:30.00,credit:70.00', 'the payment rows: cash 30, credit 70');
  -- the payment box is judged again at post (method vs kind)
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 50)), '{"payments":[{"method":"cash","amount":50}]}'::jsonb));
  perform tests.as_postgres();
  update public.purchase_invoices set draft_payments = jsonb_set(draft_payments, '{0,method}', '"bank"') where id = v_d;
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', '[{"field":"payments","line":1,"code":"cash_account_kind"}]'::jsonb, 'a cash box named for a bank payment: cash_account_kind at post');
  -- the rounding line is bounded: a residual above what rounding can leave is UNBALANCED_ENTRY and nothing is written
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  perform tests.as_postgres();
  update public.purchase_invoices set total = total + 5 where id = v_d;   -- forced: 5 SDG the lines do not carry
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e, '{"code":"UNBALANCED_ENTRY","detail":{"debit":10,"credit":15,"difference":-5,"bound":0.02}}'::jsonb,
                 'a residual of 5 above the bound (0.02 for one SDG line): UNBALANCED_ENTRY {debit, credit, difference, bound}');
  perform tests.as_postgres();
  return next is((select status from public.purchase_invoices where id = v_d), 'draft', '... nothing posted');
  update public.purchase_invoices set total = total - 4.99 where id = v_d;   -- 0.01: within the bound
  o := tests.pin_post(r, 'user', v_d);
  return next is(tests.pin_entry(c, 'purchase_invoice', v_d), '1141:10.00:0.00,2111:0.00:10.01,5515:0.01:0.00', 'a residual within the bound goes to the rounding account');
  return query select * from tests.pin_ties(c, 'pin_06: ');
end $$;

-- ------------------------------------------------------------------ pin_07 average; a receipt on a negative balance
create or replace function tests.test_pin_07_average_negative()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci');
  o jsonb; v_cog0 numeric;
begin
  perform tests.as_postgres();
  return next is((tests.stk_qty(c, a), tests.stk_avg(a)), (100::numeric, 10::numeric), 'before: 100 of A at 10');
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 100, 20))));
  perform tests.as_postgres();
  return next is((tests.stk_qty(c, a), tests.stk_avg(a), (select stock_value_base from public.item_costs where item_id = a)), (200::numeric, 15::numeric, 3000::numeric),
                 'after 100 at 20: 200 at an average of 15 (value 3,000)');
  return next is((select last_cost_base from public.item_costs where item_id = a), 20::numeric, 'the last cost is 20');
  return next is(o -> 'price_suggestions', jsonb_build_array(jsonb_build_object('item_id', a, 'unit_id', tests.tr_k(r, 'piece'), 'old_cost', 10, 'new_cost', 15,
                   'current_price', null, 'price_currency', 'SDG', 'margin_pct', null)), 'a price suggestion: the cost moved from 10 to 15');
  -- the negative balance: 5 of C sold below zero (allowed for the scenario), then 10 received at 100 => the engine's difference on cogs (5111)
  perform tests.stk_neg_off(c, 'true');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), ci, -5);
  v_cog0 := tests.stk_key_balance(c, 'cogs');
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 10, 100))));
  perform tests.as_postgres();
  return next is((tests.stk_qty(c, ci), tests.stk_avg(ci), (select stock_value_base from public.item_costs where item_id = ci)), (5::numeric, 100::numeric, 500::numeric),
                 'received on -5: 5 left at 100 (value 500)');
  return next is((select tests.pin_entry(c, 'stock_cost_diff', m.id) from public.stock_moves m where m.source_id = (o ->> 'id')::uuid),
                 '5111:500.00:0.00,1141:0.00:500.00', 'the cost of covering the deficit: Dr 5111 500 / Cr inventory 500 (owner 2 Dec)');
  return next is((select e.description from public.journal_entries e join public.stock_moves m on m.id = e.source_id
                   where e.source_type = 'stock_cost_diff' and m.source_id = (o ->> 'id')::uuid),
                 'فرق تكلفة استلام بعد رصيد سالب', '... a receipt on a negative balance keeps its memo (final fix wave A2)');
  return next is(tests.stk_key_balance(c, 'cogs') - v_cog0, 500::numeric, 'cogs grows by 500');
  return next is((select k.covered_qty from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id where m.source_id = (o ->> 'id')::uuid), 5::numeric,
                 'the move records the 5 units that covered the deficit');
  return next is(tests.pin_entry(c, 'purchase_invoice', (o ->> 'id')::uuid), '1141:1000.00:0.00,2111:0.00:1000.00', 'the invoice entry itself: 1,000');
  return query select * from tests.pin_ties(c, 'pin_07: ');
end $$;

-- ------------------------------------------------------------------ pin_08 the supplier invoice number
create or replace function tests.test_pin_08_supplier_invoice_no()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin08@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); o jsonb; v_d uuid; e jsonb;
begin
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"supplier_invoice_no":"INV-77"}'::jsonb));
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"supplier_invoice_no":" inv-77 "}'::jsonb));
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object(
                   'field', 'supplier_invoice_no', 'code', 'duplicate', 'invoice_id', o ->> 'id', 'number', o ->> 'number')))),
                 'the same number (trimmed, any case) already posted for the supplier: supplier_invoice_no/duplicate {invoice_id, number}');
  o := tests.pin_posted(r, tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(ci, 1, 10)), '{"supplier_invoice_no":"INV-77"}'::jsonb));
  return next is(o ->> 'status', 'posted', 'another supplier may use the same number');
  perform tests.pin_cancel(r, 'user', (select id from public.purchase_invoices where company_id = c and supplier_id = tests.tr_k(r, 's1') and status = 'posted'));
  o := tests.pin_post(r, 'user', v_d);
  return next is(o ->> 'status', 'posted', 'once the first is cancelled, the number is free');
  return query select * from tests.pin_ties(c, 'pin_08: ');
end $$;

-- ------------------------------------------------------------------ pin_09 a partial receipt of an order
create or replace function tests.test_pin_09_order_receipt()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  p jsonb; la uuid; lb uuid; o1 jsonb; o2 jsonb; e jsonb;
begin
  p := tests.po_new_order(r, 'user', 'w', 's1', jsonb_build_array(tests.po_l(a, 10), tests.po_l(bi, 2, jsonb_build_object('unit_id', r ->> 'carton'))),
                          '{"status":"sent"}'::jsonb);
  la := (p -> 'lines' -> 0 ->> 'line_id')::uuid; lb := (p -> 'lines' -> 1 ->> 'line_id')::uuid;
  o1 := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 4, 10, jsonb_build_object('order_line_id', la)),
                                                                   tests.pin_l(bi, 12, 2, jsonb_build_object('order_line_id', lb))),
                                         jsonb_build_object('order_id', p ->> 'id')));
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = (p ->> 'id')::uuid), 'partly_received', 'a partial receipt: partly_received');
  return next is((select string_agg(received_qty::numeric(20,2)::text, '/' order by line_no) from public.purchase_order_lines where order_id = (p ->> 'id')::uuid),
                 '4.00/1.00', '4 pieces of A, and 12 pieces of B = 1 carton of the order line');
  return next is(o1 -> 'warnings', '[]'::jsonb, 'no warning within the order');
  o2 := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 7, 10, jsonb_build_object('order_line_id', la)),
                                                                   tests.pin_l(bi, 12, 2, jsonb_build_object('order_line_id', lb)))));
  perform tests.as_postgres();
  return next is((select status from public.purchase_orders where id = (p ->> 'id')::uuid), 'received', 'everything received: received');
  return next is(o2 -> 'warnings', jsonb_build_array(jsonb_build_object('code', 'ORDER_QTY_EXCEEDED', 'line', 1,
                   'detail', jsonb_build_object('order_line_id', la, 'ordered', 10, 'received', 11))),
                 'more than ordered warns ORDER_QTY_EXCEEDED, never refuses');
  perform tests.pin_cancel(r, 'user', (o2 ->> 'id')::uuid);
  perform tests.as_postgres();
  return next is((select status || ':' || (select string_agg(received_qty::numeric(20,2)::text, '/' order by line_no) from public.purchase_order_lines where order_id = o.id)
                    from public.purchase_orders o where id = (p ->> 'id')::uuid), 'partly_received:4.00/1.00', 'the cancel takes the quantities back');
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's2', jsonb_build_array(tests.pin_l(a, 1, 1, jsonb_build_object('order_line_id', la)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"order_line_id","code":"supplier_mismatch"}]'::jsonb, 'an order line of another supplier: supplier_mismatch');
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(bi, 1, 1, jsonb_build_object('order_line_id', la)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"order_line_id","code":"item_mismatch"}]'::jsonb, '... of another item: item_mismatch');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_order_close(c, (p ->> 'id')::uuid, 'لن يصل الباقي');
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 1, jsonb_build_object('order_line_id', la)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"order_line_id","code":"order_closed","status":"closed"}]'::jsonb, '... of a closed order: order_closed');
  return query select * from tests.pin_ties(c, 'pin_09: ');
end $$;

-- ------------------------------------------------------------------ pin_10 Review Focus 2: replay
create or replace function tests.test_pin_10_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin10@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci');
  v_d uuid; v_d2 uuid; q uuid := gen_random_uuid(); o jsonb; o2 jsonb; e jsonb; fp text; s1 jsonb; s2 jsonb; sq uuid := gen_random_uuid();
begin
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 3, 10)),
           '{"payments":[{"method":"cash","amount":10}]}'::jsonb));
  o := tests.pin_post(r, 'user', v_d, q);
  perform tests.as_postgres();
  fp := tests.po_fp(c) || '/' || (select count(*) from public.document_payments where company_id = c) || '/' || (select count(*) from audit.log where company_id = c);
  o2 := tests.pin_post(r, 'user', v_d, q);
  return next is(o2 ->> 'replayed', 'true', 'the same request again: replayed:true');
  return next is(o2 - 'replayed' - 'warnings' - 'price_suggestions', o - 'warnings' - 'price_suggestions', '... with the same invoice');
  perform tests.as_postgres();
  return next is(tests.po_fp(c) || '/' || (select count(*) from public.document_payments where company_id = c) || '/' || (select count(*) from audit.log where company_id = c),
                 fp, '... and nothing written: no move, entry, payment row or audit row');
  e := tests.pin_perr(r, 'mgr_u', v_d, q);
  return next is(e, '{"code":"DUPLICATE","detail":{"field":"request_id"}}'::jsonb, 'another user with the same request id: DUPLICATE');
  v_d2 := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  e := tests.pin_perr(r, 'user', v_d2, q);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'the same request id for another invoice: request_id/conflict');
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e, '{"code":"DOCUMENT_NOT_DRAFT","detail":{"status":"posted"}}'::jsonb, 'a second post with a new request id: DOCUMENT_NOT_DRAFT');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.purchase_invoice_post(%L, %L, null)$q$, c, v_d2));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"required"}]'::jsonb, 'a post without a request id: request_id/required');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'purchase_invoice' and source_id = v_d), 1, 'one entry');
  -- the creation of a draft replays too
  s1 := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), jsonb_build_object('request_id', sq)));
  s2 := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), jsonb_build_object('request_id', sq)));
  return next is((s2 ->> 'replayed', s2 ->> 'id'), ('true'::text, s1 ->> 'id'), 'a draft saved twice with one request id: one draft, replayed');
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 2, 10)), jsonb_build_object('request_id', sq)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, '... another payload: request_id/conflict');
  e := tests.pin_serr(r, 'mgr_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), jsonb_build_object('request_id', sq)));
  return next is(e, '{"code":"DUPLICATE","detail":{"field":"request_id"}}'::jsonb, '... another user: DUPLICATE');
  return query select * from tests.pin_ties(c, 'pin_10: ');
end $$;

-- ------------------------------------------------------------------ pin_11 DRAFT_NOT_OWN
create or replace function tests.test_pin_11_draft_not_own()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin11@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); v_d uuid; e jsonb; o jsonb;
begin
  -- buyers who prepare invoices without posting them: branch managers without purchases.invoice.post (they keep purchases.order.create)
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'branch_manager', 'purchases.invoice.post', false);
  v_d := tests.pin_draft(r, 'mgr_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  return next ok(v_d is not null, 'a buyer (purchases.order.create) prepares a draft');
  e := tests.pin_serr(r, 'mgr2_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 5, 10)), jsonb_build_object('id', v_d)));
  return next is(e, '{"code":"DRAFT_NOT_OWN","detail":null}'::jsonb, 'another buyer cannot replace it: DRAFT_NOT_OWN');
  e := tests.pin_cerr(r, 'mgr2_u', v_d, null);
  return next is(e, '{"code":"DRAFT_NOT_OWN","detail":null}'::jsonb, '... nor cancel it');
  e := tests.pin_perr(r, 'mgr_u', v_d);
  return next is(e, '{"code":"INSUFFICIENT_PERMISSION","detail":{"permission":"purchases.invoice.post"}}'::jsonb, 'the buyer does not post');
  o := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 2, 10)), jsonb_build_object('id', v_d)));
  return next is((o ->> 'total')::numeric, 20::numeric, 'the owner (purchases.invoice.post at the branch) may take it over');
  perform tests.as_postgres();
  return next is((select new_data ->> 'taken_over_from' from audit.log where company_id = c and action = 'purchase_invoice_save_draft' and record_id = v_d
                   order by id desc limit 1), tests.tr_k(r, 'mgr_u')::text, '... and the audit says from whom');
  o := tests.pin_post(r, 'user', v_d);
  return next is(o ->> 'status', 'posted', 'the owner posts it');
  v_d := tests.pin_draft(r, 'mgr_u', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10))));
  o := tests.pin_cancel(r, 'mgr_u', v_d, null);
  return next is(o ->> 'status', 'cancelled', 'the creator cancels his own draft without a reason');
end $$;

-- ------------------------------------------------------------------ pin_13 dates: O33, future, closed period
create or replace function tests.test_pin_13_dates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin13@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci');
  v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_c date := make_date(extract(year from tests.dd_today())::int - 1, 12, 1); v_old date := tests.dd_od();
  v_d uuid; e jsonb; o jsonb; k1 uuid;
begin
  perform tests.dd_cover(c, v_old - 5);
  -- a future date: refused at save, and at post when forced
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('invoice_date', v_t + 1)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_date","code":"future"}]'::jsonb, 'a future date is refused at save');
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10))));
  perform tests.as_postgres();
  update public.purchase_invoices set invoice_date = v_t + 1 where id = v_d;
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', '[{"field":"invoice_date","code":"future"}]'::jsonb, '... and at post');
  -- a closed period
  perform tests.dd_period(c, v_old, 'closed');
  update public.purchase_invoices set invoice_date = v_old where id = v_d;
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a closed period: PERIOD_CLOSED');
  perform tests.dd_period(c, v_old, 'open');
  -- O33: on or before a posted count of the item in the warehouse
  k1 := tests.dd_count(r, 'w', '{}'::jsonb, jsonb_build_array(tests.cn_l(a, 100)), v_c);
  perform tests.as_postgres();
  update public.purchase_invoices set invoice_date = v_c where id = v_d;
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'invoice_date', 'code', 'before_count', 'count_id', k1,
                   'count_number', (select number from public.stock_counts where id = k1), 'count_date', v_c)),
                 'on the day of a posted count: invoice_date/before_count (O33)');
  perform tests.as_postgres();
  update public.purchase_invoices set invoice_date = v_c + 1 where id = v_d;
  o := tests.pin_post(r, 'user', v_d);
  return next is((o ->> 'status', o ->> 'invoice_date'), ('posted'::text, (v_c + 1)::text), 'the day after the count posts, with its date');
  perform tests.as_postgres();
  return next is((select (move_date at time zone 'Africa/Khartoum')::date from public.stock_moves where source_id = v_d), v_c + 1, 'the move is dated the invoice date');
  -- O33: before the opening stock of the item
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), ci, 5, 10, null, 'opening');
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), jsonb_build_object('invoice_date', v_p)));
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'invoice_date', 'code', 'before_opening', 'opening_date', v_t)),
                 'before the opening of the item: invoice_date/before_opening (O33)');
  return query select * from tests.pin_ties(c, 'pin_13: ');
end $$;

-- ------------------------------------------------------------------ pin_14 a batch number with another expiry date
create or replace function tests.test_pin_14_batch_expiry()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin14@x.test'); c uuid := tests.tr_k(r, 'company'); t uuid := tests.tr_k(r, 't');
  v_x date := tests.dd_today() + 100; v_y date := tests.dd_today() + 300; v_d uuid; e jsonb; o jsonb;
begin
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(t, 2, 10, jsonb_build_object('batch_no', 'B-7', 'expiry_date', v_x)))));
  e := tests.pin_serr(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(t, 2, 10, jsonb_build_object('batch_no', 'B-7', 'expiry_date', v_y)))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'expiry_date', 'code', 'batch_expiry_mismatch', 'existing', v_x)),
                 'the same batch number with another expiry date: batch_expiry_mismatch {existing}');
  -- a draft saved before the batch existed is refused at post
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(t, 1, 10, jsonb_build_object('batch_no', 'B-8', 'expiry_date', v_y)))));
  perform tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(t, 1, 10, jsonb_build_object('batch_no', 'B-8', 'expiry_date', v_x)))));
  e := tests.pin_perr(r, 'user', v_d);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 1, 'field', 'expiry_date', 'code', 'batch_expiry_mismatch', 'existing', v_x)),
                 '... also at post');
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(t, 3, 10, jsonb_build_object('batch_no', 'B-7', 'expiry_date', v_x)))));
  perform tests.as_postgres();
  return next is((select sum(sb.qty) from public.stock_balances sb join public.batches b on b.id = sb.batch_id where b.item_id = t and b.batch_no = 'B-7'), 5::numeric,
                 'the same batch with its own expiry date receives again (2 + 3)');
  return query select * from tests.pin_ties(c, 'pin_14: ');
end $$;

-- ------------------------------------------------------------------ pin_15 every write is audited
create or replace function tests.test_pin_15_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('pin15@x.test'); c uuid := tests.tr_k(r, 'company'); ci uuid := tests.tr_k(r, 'ci'); v_d uuid; o jsonb;
begin
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)),
           '{"extra_costs":[{"amount":5,"paid_by":"supplier"}]}'::jsonb));
  o := tests.pin_post(r, 'user', v_d);
  perform tests.pin_cancel(r, 'user', v_d);
  perform tests.as_postgres();
  return next is((select string_agg(action, ',' order by id) from audit.log where company_id = c and record_id = v_d
                   and action like 'purchase_invoice%'), 'purchase_invoice_save_draft,purchase_invoice_post,purchase_invoice_cancel',
                 'the three RPC events');
  return next is((select new_data ->> 'request_id' from audit.log where company_id = c and record_id = v_d and action = 'purchase_invoice_post'),
                 (select post_request_id::text from public.purchase_invoices where id = v_d), 'the post event carries its request id');
  return next ok((select count(*) from audit.log where company_id = c and table_name = 'purchase_invoices' and record_id = v_d and action not like 'purchase_invoice%') >= 3,
                 'the row trigger logs the invoice rows (insert, totals, post, cancel)');
  return next ok(exists (select 1 from audit.log where company_id = c and table_name = 'purchase_invoice_lines')
                 and exists (select 1 from audit.log where company_id = c and table_name = 'purchase_invoice_extra_costs'),
                 '... and the lines and extra costs');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'reverse' and record_id = (o ->> 'entry_id')::uuid), 'the reversal of the entry is audited');
end $$;
