-- T005 Task 6 (migration 20270120000006): supplier payments (supplier_payment_post), the direction rule of the settlement engine, the AP aging
-- (report_ap_aging), the purchases summary (report_purchases_summary) and the owner dashboard's purchase blocks.
--   spay_01 isolation: companies (RLS, RPC), branches (a B accountant: scope, plan, reads), who pays and who reads; audit
--   spay_02 one payment over 3 invoices, the oldest debt first (the opening line first, on account), explicit allocations and their refusals
--   spay_03 Review Focus 1: a USD invoice at 2,600 paid from an SDG box at 2,700 => 5511 Dr 10,000 and the supplier's 2111 at zero in USD;
--           S29 mirror (not_fully_allocated); a USD box pays the dollars
--   spay_04 an advance (allocations []) then an invoice: the advance absorbs it; a purchase return nets against the invoice in the automatic plan
--   spay_05 an earned discount => Cr 4214, allocated with the amount; its refusals
--   spay_06 Review Focus 2: replay (same request => replayed, nothing written; another user => DUPLICATE; another payload => request_id/conflict)
--   spay_07 voucher_cancel releases the allocations (the invoice is open again and may be cancelled); a named opening line holds its entry
--   spay_08 carry 1, the direction rule: payment -> purchase_return refused, receipt -> purchase_return accepted (bounded by the supplier's debit
--           balance), receipt -> purchase_invoice refused, payment -> purchase_invoice accepted; customers unchanged
--           (fix round 1 m2) the SUM of a receipt's return lines is bounded by the supplier's debit balance; (m3) a customer receipt
--           naming a sales invoice still posts, naming a purchase invoice is party_mismatch
--   spay_10 (fix round 1 m1) the generic voucher path naming a purchase document needs purchases.payment.post and inventory.cost.view
--   spay_11 (final fix wave A1) supplier_payment_post and its replay need inventory.cost.view; a purchases.payment.post holder without it
--           reads no allocation to a purchase invoice (voucher_allocations_select)
--   spay_09 carry 4: the opening undo is refused only when the opening itself was touched (a payment allocated to an invoice no longer blocks it)
--   apag_01 the aging per supplier = his statement = his ledger; sum per currency = 2111 per currency; buckets by days past due
--   apag_02 totals_only = the full totals for a branch-scoped member; rights
--   psum_01 report_purchases_summary by supplier / item / day: same totals; rights and filters
--   dash_01 «recent» lists the purchase invoice; payables_due_7d; a cashier sees neither the purchase nor payables
-- Every scenario ends with tests.ppay_ties: balance = sum(moves); stock ledger = stock value; one voucher entry per posted voucher; every entry
-- balances; the ap control = its supplier lines; per supplier the open items = his ledger balance.
-- Helpers: purchases_orders/orders.test.sql (tests.po_new: sinv_new + suppliers `s1` SDG, `s2` USD), inventory/transfers.test.sql (tests.tr_k),
-- inventory/catalog.test.sql (tests.inv_err), inventory/stock_engine.test.sql (tests.stk_ties), accounting/accounts.test.sql (tests.acc_new_company).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- po_new + an accountant of all branches `acc_u`, an accountant of B only `accb_u`, the SDG box of B `boxb`, s1 with 30 days terms, today
create or replace function tests.ppay_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.po_new(p_email); c uuid := tests.tr_k(r, 'company'); v_a uuid; v_b uuid; v_tz text;
begin
  perform tests.as_postgres();
  v_a := tests.create_user('acc.' || p_email); perform tests.add_member(c, v_a, 'accountant', null);
  v_b := tests.create_user('accb.' || p_email); perform tests.add_member(c, v_b, 'accountant', array['B']);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_upsert(c, jsonb_build_object('id', r ->> 's1', 'payment_terms_days', 30));
  perform tests.as_postgres();
  select timezone into v_tz from public.companies where id = c;
  return r || jsonb_build_object('acc_u', v_a, 'accb_u', v_b, 'today', (now() at time zone v_tz)::date,
    'boxb', (select id from public.cash_accounts where company_id = c and branch_id = tests.tr_k(r, 'b') and kind = 'cash' and currency = 'SDG'));
end $$;

-- a new SDG supplier (as the owner); returns its id
create or replace function tests.ppay_sup(r jsonb, p_name text, p_cur text default 'SDG')
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return (public.supplier_upsert(tests.tr_k(r, 'company'), jsonb_build_object('name', p_name, 'currency', p_cur)) ->> 'id')::uuid;
end $$;

-- a posted purchase invoice of item `a` into a warehouse key (default `w`, MAIN), as the owner; p_sup a uuid
create or replace function tests.ppay_inv(r jsonb, p_sup uuid, p_qty numeric, p_cost numeric, p_extra jsonb default '{}'::jsonb, p_wh text default 'w')
returns jsonb language plpgsql as $$
declare c uuid := tests.tr_k(r, 'company'); v_id uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_id := (public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> p_wh, 'supplier_id', p_sup, 'lines', jsonb_build_array(
            jsonb_build_object('item_id', r ->> 'a', 'qty', p_qty, 'unit_cost', p_cost))) || coalesce(p_extra, '{}'::jsonb)) ->> 'id')::uuid;
  return public.purchase_invoice_post(c, v_id, gen_random_uuid());
end $$;

-- supplier_payment_post as a user (a request id is added unless the payload has one)
create or replace function tests.ppay_pay(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.supplier_payment_post(tests.tr_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid()) || p_payload);
end $$;

create or replace function tests.ppay_err(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'),
                              jsonb_build_object('request_id', gen_random_uuid()) || p_payload));
end $$;

-- the supplier's ledger balance in his currency (credit - debit): what we owe him
create or replace function tests.ppay_bal(p_company uuid, p_sup uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(sum(case when s.currency = 'SDG' then l.credit - l.debit when l.currency = 'USD' and l.credit > 0 then l.amount_currency
                           when l.currency = 'USD' then -l.amount_currency else 0 end), 0)
    from public.journal_lines l
    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
    join public.suppliers s on s.company_id = l.company_id and s.id = l.party_id
   where l.company_id = p_company and l.party_type = 'supplier' and l.party_id = p_sup and e.status = 'posted' and e.source_type <> 'reversal');
end $$;

-- owed of one open item (company-wide); 0 when the item is not listed (as postgres: the helper is private)
create or replace function tests.ppay_owed(p_company uuid, p_sup uuid, p_doc uuid)
returns numeric language plpgsql as $$
begin
  perform tests.as_postgres();
  return coalesce((select o.owed from private.supplier_open_items(p_company, p_sup) o where o.doc_id = p_doc), 0);
end $$;

-- the lines of a voucher's entry: code:D|C:amount[:USD x] in line order
create or replace function tests.ppay_lines(p_company uuid, p_voucher uuid)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(string_agg(a.code || ':' || case when l.debit > 0 then 'D:' || l.debit::numeric(20,2) else 'C:' || l.credit::numeric(20,2) end
                             || case when l.currency <> 'SDG' then ':USD ' || l.amount_currency::numeric(20,2) else '' end, ' ' order by l.line_no), '')
    from public.vouchers v
    join public.journal_lines l on l.company_id = v.company_id and l.entry_id = v.journal_entry_id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where v.company_id = p_company and v.id = p_voucher);
end $$;

-- the voucher payload of a supplier receipt / payment through the accounting path (as a user); returns the voucher id after posting
-- (p_surplus: his yes to a payment above the debt, T014-3)
create or replace function tests.ppay_vch(r jsonb, p_user text, p_type text, p_sup uuid, p_amount numeric, p_allocs jsonb, p_surplus numeric default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := (public.voucher_save_draft(tests.tr_k(r, 'company'), jsonb_build_object('type', p_type, 'cash_account_id', r ->> 'box', 'party_type', 'supplier',
          'party_id', p_sup, 'amount', p_amount, 'allocations', p_allocs)) ->> 'id')::uuid;
  if p_surplus is null then
    perform public.voucher_post(tests.tr_k(r, 'company'), v);
  else
    perform tests.vc_post_yes(tests.tr_k(r, 'company'), v, p_surplus);
  end if;
  return v;
end $$;

-- the invariants proved after each scenario
create or replace function tests.ppay_ties(p_company uuid, p_label text)
returns setof text language plpgsql as $$
begin
  perform tests.as_postgres();
  return next is((select count(*)::int from (
                    select item_id, warehouse_id, batch_id, sum(qty) from public.stock_moves where company_id = p_company group by 1, 2, 3
                    except select item_id, warehouse_id, batch_id, qty from public.stock_balances where company_id = p_company) x), 0,
                 p_label || 'balance = sum(moves)');
  return query select * from tests.stk_ties(p_company, p_label);
  return next is((select count(*)::int from public.vouchers v
                   where v.company_id = p_company and v.status <> 'draft'
                     and (select count(*) from public.journal_entries e where e.company_id = p_company and e.source_type = 'voucher'
                                                                          and e.source_id = v.id and e.id = v.journal_entry_id) <> 1), 0,
                 p_label || 'every posted voucher has exactly one voucher entry');
  return next is((select count(*)::int from public.journal_entries e
                   where e.company_id = p_company
                     and (select sum(l.debit) - sum(l.credit) from public.journal_lines l where l.company_id = p_company and l.entry_id = e.id) <> 0), 0,
                 p_label || 'every entry balances');
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                   where l.company_id = p_company and a.system_key = 'ap' and l.party_id is null), 0,
                 p_label || 'every ap line names its supplier (sub-ledger = control account)');
  return next is((select count(*)::int from public.suppliers s
                   where s.company_id = p_company
                     and coalesce((select sum(case when o.kind = 'advance' then -o.owed else o.owed end)
                                     from private.supplier_open_items(p_company, s.id) o), 0) <> tests.ppay_bal(p_company, s.id)), 0,
                 p_label || 'per supplier: open items (owed - advance) = his ledger balance');
end $$;

-- ------------------------------------------------------------------ spay_01 isolation, rights, scope, audit
create or replace function tests.test_spay_01_isolation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay01@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1');
  o jsonb := tests.acc_new_company('spay01o@x.test'); oc uuid := (o ->> 'company')::uuid; ou uuid := (o ->> 'user')::uuid;
  i1 jsonb; ib jsonb; p jsonb; pb jsonb; e jsonb;
begin
  i1 := tests.ppay_inv(r, s, 10, 100);
  ib := tests.ppay_inv(r, s, 5, 100, '{}'::jsonb, 'wb');
  p := tests.ppay_pay(r, 'user', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 400, 'reference', 'BK-1',
                                                    'attachment_path', c || '/bankak-1.jpg', 'allocations', jsonb_build_array(
                                                    jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i1 ->> 'id', 'amount', 400))));
  return next ok(p ->> 'number' like 'PAY-%', 'a supplier payment is a PAY voucher');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and action = 'supplier_payment_post' and record_id = (p ->> 'id')::uuid), 1,
                 'the payment is audited (supplier_payment_post)');
  -- companies
  perform tests.as_user(ou);
  return next is((select count(*)::int from public.vouchers where id = (p ->> 'id')::uuid)
                 + (select count(*)::int from public.voucher_allocations where voucher_id = (p ->> 'id')::uuid), 0,
                 'the owner of another company reads none of our payments or their allocations');
  e := tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, oc, jsonb_build_object('request_id', gen_random_uuid(),
         'supplier_id', s, 'cash_account_id', (select id from public.cash_accounts where company_id = oc limit 1), 'amount', 1)));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"supplier_id","code":"not_found"}]', 'he cannot pay our supplier through his company');
  return next is(tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', gen_random_uuid(),
                 'supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1))) ->> 'code', 'NOT_A_MEMBER', '... nor pay in our company');
  return next is(tests.inv_err(format($q$select public.report_ap_aging(%L, '{}')$q$, c)) ->> 'code', 'NOT_A_MEMBER', '... nor read our AP aging');
  -- rights: a cashier and a branch manager do not pay; the cashier reads nothing
  e := tests.ppay_err(r, 'cash_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.payment.post', 'a cashier pays no supplier');
  e := tests.ppay_err(r, 'bm_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'boxb', 'amount', 1));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.payment.post', '... nor a branch manager');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.vouchers where company_id = c and party_type = 'supplier'), 0, 'a cashier reads no supplier payment');
  return next is(tests.inv_err(format($q$select public.report_ap_aging(%L, '{}')$q$, c)) ->> 'code', 'INSUFFICIENT_PERMISSION', '... nor the AP aging');
  -- branches: the accountant of B pays from B only, his plan sees B's invoices only, he names no MAIN invoice
  e := tests.ppay_err(r, 'accb_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the accountant of B cannot pay from a MAIN box');
  e := tests.ppay_err(r, 'accb_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'boxb', 'amount', 100,
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i1 ->> 'id', 'amount', 100))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","line":1,"code":"not_found"}]', '... nor name a MAIN invoice');
  pb := tests.ppay_pay(r, 'accb_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'boxb', 'amount', 700, 'confirm_surplus', 200,   -- T014-3: his yes to 200 above the debt
                                                      'attachment_path', c || '/bankak-b.jpg'));
  return next is(pb -> 'allocations' -> 0 ->> 'document_id', ib ->> 'id', 'his automatic plan takes the B invoice ...');
  return next is(((pb -> 'allocations' -> 0 ->> 'amount')::numeric, (pb ->> 'unallocated')::numeric, jsonb_array_length(pb -> 'allocations')),
                 ((ib ->> 'balance_due')::numeric, 700 - (ib ->> 'balance_due')::numeric, 1), '... only, the rest on account');
  perform tests.as_user(tests.tr_k(r, 'accb_u'));
  return next is((select count(*)::int from public.vouchers where company_id = c and party_type = 'supplier'), 1, 'he reads the B payment, not the MAIN one');
  -- I: with only purchases.payment.post (the cash and sales rights and the profit view withdrawn from his role) he still reads his supplier
  -- payment, its allocation and its receipt image, and uploads one; the AP aging then has no totals
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  select c, 'accountant', x, false from unnest(array['cash.vouchers.post', 'cash.expense.post', 'reports.profit.view', 'sales.receipt.post',
                                                    'sales.invoice.create', 'sales.invoice.post']) x;
  insert into storage.objects (bucket_id, name) values ('payment-attachments', c || '/bankak-1.jpg'), ('payment-attachments', c || '/bankak-b.jpg');
  perform tests.as_user(tests.tr_k(r, 'accb_u'));
  return next is(((select count(*)::int from public.vouchers where company_id = c), (select count(*)::int from public.voucher_allocations where company_id = c),
                  (select string_agg(name, ',') from storage.objects where bucket_id = 'payment-attachments' and name like c || '/%')),
                 (1, 1, c || '/bankak-b.jpg'), 'purchases.payment.post alone: his B payment, its allocation and its image (not the MAIN one)');
  return next lives_ok(format($q$insert into storage.objects (bucket_id, name) values ('payment-attachments', %L)$q$, c || '/bankak-new.jpg'),
                       '... and he uploads a receipt image');
  return next ok(not (public.report_ap_aging(c, '{}') ? 'totals'), 'without reports.profit.view the AP aging has no totals');
  e := tests.inv_err(format($q$select public.report_ap_aging(%L, '{"totals_only": true}')$q$, c));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:reports.profit.view', '... and totals_only is refused');
  return query select * from tests.ppay_ties(c, 'spay_01: ');
end $$;

-- ------------------------------------------------------------------ spay_02 three invoices, the oldest debt first
create or replace function tests.test_spay_02_oldest_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay02@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1');
  op jsonb; ol uuid; i1 jsonb; i2 jsonb; i3 jsonb; p jsonb; e jsonb; v_t numeric;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  op := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main',
          'lines', jsonb_build_array(jsonb_build_object('amount', 500,
          'due_date', make_date(extract(year from (r ->> 'today')::date)::int, 1, 1) + 29))));   -- a day before the invoices' at the latest: the oldest debt on 1 January too
  select l.id into ol from public.journal_lines l where l.company_id = c and l.entry_id = (op ->> 'entry_id')::uuid and l.party_id = s;
  i1 := tests.ppay_inv(r, s, 10, 100);
  i2 := tests.ppay_inv(r, s, 10, 100);
  i3 := tests.ppay_inv(r, s, 10, 100);
  v_t := (i1 ->> 'balance_due')::numeric;
  return next is(v_t, 1000.00, 'each invoice owes 1,000');
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 2800));
  return next is((select jsonb_agg(jsonb_build_array(a ->> 'document_id', (a ->> 'amount')::numeric)) from jsonb_array_elements(p -> 'allocations') a),
                 jsonb_build_array(jsonb_build_array(i1 ->> 'id', 1000), jsonb_build_array(i2 ->> 'id', 1000), jsonb_build_array(i3 ->> 'id', 300)),
                 'the plan pays the oldest first: the opening (on account), then invoices 1 and 2 in full and 300 of invoice 3');
  return next is((p ->> 'unallocated')::numeric, 500.00, 'the opening''s part stays on account');
  return next is(tests.ppay_lines(c, (p ->> 'id')::uuid), '2111:D:2800.00 1111:C:2800.00', 'Dr 2111 / Cr the box');
  return next is((tests.ppay_owed(c, s, ol), tests.ppay_owed(c, s, (i1 ->> 'id')::uuid), tests.ppay_owed(c, s, (i3 ->> 'id')::uuid)),
                 (0::numeric, 0::numeric, 700::numeric), 'the opening and invoice 1 owe nothing, invoice 3 owes 700');
  return next is(tests.ppay_bal(c, s), 700.00, 'the supplier''s ledger: 700 owed');
  -- explicit allocations: shape, duplicate, before_invoice / unknown type, exceeds_open (allocate_settlement)
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 100, 'allocations', jsonb_build_array(
         jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i3 ->> 'id', 'amount', 50),
         jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i3 ->> 'id', 'amount', 50),
         jsonb_build_object('document_type', 'sales_invoice', 'document_id', i3 ->> 'id', 'amount', 1),
         jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i3 ->> 'id', 'amount', 1.005))));
  return next is(e -> 'detail' -> 'errors', '[{"line":2,"code":"duplicate","field":"allocations"},{"line":3,"code":"unknown_document_type","field":"allocations"},{"line":4,"code":"invalid","field":"allocations"}]'::jsonb,
                 'explicit lines: duplicate, unknown type, 3 decimals');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 900, 'allocations', jsonb_build_array(
         jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i1 ->> 'id', 'amount', 900))));
  return next ok(e -> 'detail' -> 'errors' @> jsonb_build_array(jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'document_id', i1 ->> 'id')),
                 'a paid invoice cannot be named again (exceeds_open)');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 100, 'payment_date', '2001-01-01',
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i3 ->> 'id', 'amount', 100))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","code":"before_invoice"}]', 'a back-dated payment cannot settle a later invoice');
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 700, 'allocations', jsonb_build_array(
         jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i3 ->> 'id', 'amount', 700))));
  return next is(((p ->> 'unallocated')::numeric, tests.ppay_bal(c, s), tests.ppay_owed(c, s, (i3 ->> 'id')::uuid)), (0::numeric, 0::numeric, 0::numeric),
                 'a named payment closes invoice 3: the supplier owes nothing and is owed nothing');
  return query select * from tests.ppay_ties(c, 'spay_02: ');
end $$;

-- ------------------------------------------------------------------ spay_03 Review Focus 1: USD invoice, SDG box, higher rate => 5511
create or replace function tests.test_spay_03_usd_fx_loss()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay03@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's2');
  i jsonb; i2 jsonb; p jsonb; e jsonb; x jsonb; v uuid;
begin
  i := tests.ppay_inv(r, s, 10, 10, '{"exchange_rate": 2600}'::jsonb);
  return next is(((i ->> 'balance_due')::numeric, (i ->> 'exchange_rate')::numeric), (100.00::numeric, 2600::numeric), 'a USD invoice of 100 at 2,600');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 280000));
  return next is(e -> 'detail' -> 'errors', '[{"code":"not_fully_allocated","rule":"invoices_only","field":"amount","expected":270000.00}]'::jsonb,
                 'S29 mirror: an SDG payment to a USD supplier is taken by USD invoices in full (expected 270,000)');
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 270000));
  return next is(((p -> 'allocations' -> 0 ->> 'amount')::numeric, (p -> 'allocations' -> 0 ->> 'rate_doc')::numeric,
                  (p -> 'allocations' -> 0 ->> 'rate_pay')::numeric, (p ->> 'fx_diff_base')::numeric),
                 (100::numeric, 2600::numeric, 2700::numeric, 10000::numeric), 'the payment takes the 100 dollars at 2,700: a difference of 10,000');
  return next is(tests.ppay_lines(c, (p ->> 'id')::uuid), '2111:D:270000.00:USD 100.00 5511:D:10000.00 1111:C:270000.00 2111:C:10000.00',
                 'Dr 2111 100 USD at 2,700, Dr 5511 10,000 (fx_loss), Cr the SDG box, Cr 2111 10,000 (the booked value)');
  return next is(tests.ppay_bal(c, s), 0.00, 'the supplier''s 2111 is zero in USD');
  return next is((select sum(l.credit - l.debit) from public.journal_lines l where l.company_id = c and l.party_type = 'supplier' and l.party_id = s), 0.00,
                 '... and in SDG (no fx difference left on the supplier)');
  -- a USD box pays a second invoice in dollars at the voucher's rate (5511 for the difference)
  i2 := tests.ppay_inv(r, s, 5, 10, '{"exchange_rate": 2600}'::jsonb);
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'usdbox', 'amount', 50));
  return next is(((p -> 'allocations' -> 0 ->> 'amount')::numeric, (p ->> 'fx_diff_base')::numeric, tests.ppay_bal(c, s)),
                 (50::numeric, 5000::numeric, 0::numeric), 'a USD box pays 50 dollars: fx 5,000 to 5511, the supplier at zero');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', tests.tr_k(r, 's1'), 'cash_account_id', r ->> 'usdbox', 'amount', 1));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"cash_account_id","code":"currency_mismatch"}]', 'a USD box never pays an SDG supplier');
  -- carry 1: the difference follows the voucher's direction: a USD return (at the invoice's 2,600) refunded into an SDG box at 2,700 is a GAIN
  perform tests.as_user(tests.tr_k(r, 'user'));
  x := public.purchase_return_post(c, jsonb_build_object('invoice_id', i ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', i -> 'lines' -> 0 ->> 'line_id', 'qty', 2))), gen_random_uuid());
  v := tests.ppay_vch(r, 'acc_u', 'receipt', s, 54000, jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 20)));
  return next is((tests.ppay_lines(c, v), tests.ppay_bal(c, s)),
                 ('1111:D:54000.00 2111:D:2000.00 2111:C:54000.00:USD 20.00 4211:C:2000.00'::text, 0::numeric),
                 'the refund of 20 USD: Dr the box 54,000, Cr 2111 20 USD, the 2,000 difference to 4211 (fx_gain); the supplier at zero');
  return query select * from tests.ppay_ties(c, 'spay_03: ');
end $$;

-- ------------------------------------------------------------------ spay_04 an advance, then an invoice; a return nets in the plan
create or replace function tests.test_spay_04_advance()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay04@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد مقدم'); s4 uuid := tests.ppay_sup(r, 'مورد مرتجع');
  i jsonb; i4 jsonb; p jsonb; a jsonb;
begin
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 600, 'allocations', '[]'::jsonb));
  return next is((jsonb_array_length(p -> 'allocations'), (p ->> 'unallocated')::numeric), (0, 600::numeric), 'an empty list: all 600 on account');
  return next is(tests.ppay_bal(c, s), -600.00, 'the supplier''s 2111 turns debit (an advance)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  a := public.report_ap_aging(c, jsonb_build_object('supplier_id', s));
  return next is(((a -> 'rows' -> 0 ->> 'advance')::numeric, (a -> 'rows' -> 0 ->> 'balance')::numeric), (600::numeric, -600::numeric), 'the aging shows the advance');
  i := tests.ppay_inv(r, s, 10, 100);
  return next is(tests.ppay_owed(c, s, (i ->> 'id')::uuid), 400.00, 'the later invoice: the advance absorbs 600, 400 owed');
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1000, 'confirm_surplus', 600));   -- T014-3: his yes
  return next is(((p -> 'allocations' -> 0 ->> 'amount')::numeric, (p ->> 'unallocated')::numeric), (400::numeric, 600::numeric),
                 'an automatic payment takes only what the invoice still owes (400), the rest is a new advance');
  -- a purchase return nets against the invoice in the automatic plan
  i4 := tests.ppay_inv(r, s4, 10, 100);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_return_post(c, jsonb_build_object('invoice_id', i4 ->> 'id', 'lines', jsonb_build_array(
            jsonb_build_object('original_line_id', i4 -> 'lines' -> 0 ->> 'line_id', 'qty', 3))), gen_random_uuid());
  return next is(tests.ppay_owed(c, s4, (i4 ->> 'id')::uuid), 700.00, 'after a return of 300 the invoice owes 700');
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s4, 'cash_account_id', r ->> 'box', 'amount', 700));
  return next is(((p -> 'allocations' -> 0 ->> 'amount')::numeric, (p ->> 'unallocated')::numeric, tests.ppay_bal(c, s4)), (700::numeric, 0::numeric, 0::numeric),
                 'the automatic plan nets the return: 700 settles the supplier');
  return query select * from tests.ppay_ties(c, 'spay_04: ');
end $$;

-- ------------------------------------------------------------------ spay_05 earned discount => Cr 4214
create or replace function tests.test_spay_05_discount()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay05@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد خصم');
  i jsonb; p jsonb; e jsonb;
begin
  i := tests.ppay_inv(r, s, 10, 100);
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 950, 'discount_earned', 0.001));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"discount_earned","code":"invalid"}]', 'a discount to the cent only');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 950, 'discount_earned', 50, 'allocations', '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"code":"exceeds_allocated","field":"discount_earned","allocated":0}]'::jsonb,
                 'a discount is never left on account (exceeds_allocated)');
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 950, 'discount_earned', 50));
  return next is(((p -> 'allocations' -> 0 ->> 'amount')::numeric, (p ->> 'discount_earned')::numeric, (p ->> 'unallocated')::numeric),
                 (1000::numeric, 50::numeric, 0::numeric), '950 paid + 50 discount settle the invoice of 1,000');
  return next is(tests.ppay_lines(c, (p ->> 'id')::uuid), '2111:D:1000.00 1111:C:950.00 4214:C:50.00', 'Dr 2111 1,000 / Cr the box 950 / Cr 4214 50');
  return next is(tests.ppay_bal(c, s), 0.00, 'the supplier is settled');
  perform tests.ppay_inv(r, s, 1, 100);
  perform tests.as_postgres();
  update public.accounts set is_active = false where company_id = c and code = '4214';
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 90, 'discount_earned', 10));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"discount_earned","code":"account_missing","account_code":"4214"}]',
                 'no active 4214: discount_earned/account_missing (the accounts screen fixes it)');
  return query select * from tests.ppay_ties(c, 'spay_05: ');
end $$;

-- ------------------------------------------------------------------ spay_06 Review Focus 2: replay
create or replace function tests.test_spay_06_replay()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay06@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1');
  q uuid := gen_random_uuid(); pl jsonb; p1 jsonb; p2 jsonb; e jsonb; nv int; ne int;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  pl := jsonb_build_object('request_id', q, 'supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 300);
  p1 := tests.ppay_pay(r, 'acc_u', pl);
  select count(*) into nv from public.vouchers where company_id = c;
  select count(*) into ne from public.journal_entries where company_id = c;
  p2 := tests.ppay_pay(r, 'acc_u', pl);
  return next is(p2 ->> 'replayed', 'true', 'the same request again: replayed');
  return next is(p2 - 'replayed' - 'warnings', p1 - 'warnings', '... with the same result');
  return next is(((select count(*)::int from public.vouchers where company_id = c), (select count(*)::int from public.journal_entries where company_id = c)),
                 (nv, ne), '... and nothing written');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, c, pl));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'field'), 'DUPLICATE:request_id', 'another user with the same request: DUPLICATE');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  e := tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, c, pl || '{"amount": 301}'));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"request_id","code":"conflict"}]', 'the same request with another payload: request_id/conflict');
  perform public.voucher_cancel(c, (p1 ->> 'id')::uuid, 'خطأ');
  e := tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, c, pl));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"request_id","code":"conflict"}]', 'a request whose payment was cancelled: request_id/conflict');
  e := tests.ppay_err(r, 'acc_u', '{"amount": 1}'::jsonb - 'request_id');
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"supplier_id","code":"required"}]', 'the payload is judged after the request id');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  e := tests.inv_err(format($q$select public.supplier_payment_post(%L, '{"amount": 1}'::jsonb)$q$, c));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"request_id","code":"required"}]', 'a request id is required');
  return query select * from tests.ppay_ties(c, 'spay_06: ');
end $$;

-- ------------------------------------------------------------------ spay_07 voucher_cancel releases the allocations
create or replace function tests.test_spay_07_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay07@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد إلغاء');
  i jsonb; p jsonb; p2 jsonb; e jsonb; op jsonb; ol uuid;
begin
  i := tests.ppay_inv(r, s, 10, 100);
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1000));
  return next is(tests.ppay_owed(c, s, (i ->> 'id')::uuid), 0.00, 'paid: the invoice owes nothing');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.purchase_invoice_cancel(%L, %L, 'x')$q$, c, i ->> 'id'));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'reason'), 'IN_USE:has_settlements', 'a paid invoice cannot be cancelled');
  perform public.voucher_cancel(c, (p ->> 'id')::uuid, 'سداد خاطئ');
  perform tests.as_postgres();
  return next is((tests.ppay_owed(c, s, (i ->> 'id')::uuid), tests.ppay_bal(c, s), private.document_allocated(c, 'purchase_invoice', (i ->> 'id')::uuid)),
                 (1000::numeric, 1000::numeric, 0::numeric), 'the cancel releases the allocation: the invoice owes 1,000 again');
  p2 := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1000));
  return next is((p2 -> 'allocations' -> 0 ->> 'amount')::numeric, 1000.00, 'a new payment allocates it again');
  -- a named opening line: its entry cannot be reversed while a posted payment names it
  perform tests.as_user(tests.tr_k(r, 'user'));
  op := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', tests.tr_k(r, 's1'), 'branch_id', r ->> 'main',
          'lines', jsonb_build_array(jsonb_build_object('amount', 800))));
  select l.id into ol from public.journal_lines l where l.company_id = c and l.entry_id = (op ->> 'entry_id')::uuid and l.party_type = 'supplier';
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', tests.tr_k(r, 's1'), 'cash_account_id', r ->> 'box', 'amount', 300,
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', ol, 'amount', 300))));
  return next is(((p -> 'allocations' -> 0 ->> 'document_type'), tests.ppay_owed(c, tests.tr_k(r, 's1'), ol)), ('supplier_credit'::text, 500::numeric),
                 'a payment names the opening line (supplier_credit): it owes 500');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', tests.tr_k(r, 's1'), 'cash_account_id', r ->> 'box', 'amount', 600,
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', ol, 'amount', 600))));
  return next ok(e -> 'detail' -> 'errors' @> jsonb_build_array(jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'open', 500)),
                 'never above what it still owes (exceeds_open {open})');
  perform tests.as_postgres();
  e := tests.inv_err(format($q$select private.reverse_journal(%L, %L, %L, 'x')$q$, c, op ->> 'entry_id', r ->> 'today'));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'document_type'), 'IN_USE:supplier_credit', 'its entry cannot be reversed while the payment stands');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box',
         'party_type', 'supplier', 'party_id', r ->> 's1', 'amount', 1, 'allocations', jsonb_build_array(
           jsonb_build_object('document_type', 'supplier_credit', 'document_id', ol, 'amount', 1)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","code":"not_allowed","document_type":"supplier_credit"}]',
                 'only supplier_payment_post names a supplier credit line');
  perform public.voucher_cancel(c, (p ->> 'id')::uuid, 'x');
  return next is(tests.ppay_owed(c, tests.tr_k(r, 's1'), ol), 800.00, 'cancelled: the opening owes 800 again');
  return query select * from tests.ppay_ties(c, 'spay_07: ');
end $$;

-- ------------------------------------------------------------------ spay_08 carry 1: the direction rule
create or replace function tests.test_spay_08_direction()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay08@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد اتجاه');
  s2 uuid := tests.ppay_sup(r, 'مورد مرتجعين'); i jsonb; x jsonb; x2 jsonb; p jsonb; e jsonb; v uuid; si uuid;
begin
  i := tests.ppay_inv(r, s, 10, 100);
  p := tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1000));
  perform tests.as_user(tests.tr_k(r, 'user'));
  x := public.purchase_return_post(c, jsonb_build_object('invoice_id', i ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', i -> 'lines' -> 0 ->> 'line_id', 'qty', 2))), gen_random_uuid());
  return next is(tests.ppay_bal(c, s), -200.00, 'a return after payment: the supplier owes us 200');
  perform tests.as_postgres();
  return next is((select voucher_type from private.settlement_sources where document_type = 'purchase_return'), 'receipt',
                 'a purchase return is registered, settled by a receipt');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 200, 'allocations', jsonb_build_array(
         jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 200))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","line":1,"code":"wrong_direction"}]', 'supplier_payment_post never names a return');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box',
         'party_type', 'supplier', 'party_id', s, 'amount', 200, 'allocations', jsonb_build_array(
           jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 200)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","line":1,"code":"wrong_direction"}]', 'a payment voucher naming a return: refused at save');
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box',
         'party_type', 'supplier', 'party_id', s, 'amount', 200, 'allocations', jsonb_build_array(
           jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 200)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","line":1,"code":"wrong_direction"}]', 'a supplier receipt naming an invoice: refused');
  -- above what the supplier owes us (his debit balance): exceeds_open at posting
  e := tests.inv_err(format($q$select tests.ppay_vch(%L::jsonb, 'acc_u', 'receipt', %L, 300, %L::jsonb)$q$, r, s,
         jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 300))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","code":"exceeds_open"}]', 'a refund above the return is refused');
  v := tests.ppay_vch(r, 'acc_u', 'receipt', s, 200, jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 200)));
  return next is((tests.ppay_lines(c, v), tests.ppay_bal(c, s)), ('1111:D:200.00 2111:C:200.00'::text, 0::numeric),
                 'a supplier receipt takes the return''s 200 back: the supplier is settled');
  perform tests.as_postgres();
  return next is((select coalesce(sum(o.owed), 0) from private.supplier_open_items(c, s) o), 0.00, 'no open item is left on either side');
  e := tests.inv_err(format($q$select tests.ppay_vch(%L::jsonb, 'acc_u', 'receipt', %L, 1, %L::jsonb)$q$, r, s,
         jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 1))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","code":"exceeds_open"}]', 'a refunded return is not refunded twice');
  v := tests.ppay_vch(r, 'acc_u', 'payment', s, 50, jsonb_build_array(), 50);   -- T014-3: nothing is owed, his yes to 50
  return next is(tests.ppay_bal(c, s), -50.00, 'a payment voucher without allocations still posts (an advance)');
  -- m2: two returns of 300 after a paid invoice (he owes 600), then 300 refunded on account (he owes 300): one receipt naming both returns
  -- for 300 each passes line by line (each <= 300) but not together
  i := tests.ppay_inv(r, s2, 10, 100);
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s2, 'cash_account_id', r ->> 'box', 'amount', 1000));
  perform tests.as_user(tests.tr_k(r, 'user'));
  x := public.purchase_return_post(c, jsonb_build_object('invoice_id', i ->> 'id', 'lines', jsonb_build_array(
         jsonb_build_object('original_line_id', i -> 'lines' -> 0 ->> 'line_id', 'qty', 3))), gen_random_uuid());
  x2 := public.purchase_return_post(c, jsonb_build_object('invoice_id', i ->> 'id', 'lines', jsonb_build_array(
          jsonb_build_object('original_line_id', i -> 'lines' -> 0 ->> 'line_id', 'qty', 3))), gen_random_uuid());
  perform tests.ppay_vch(r, 'acc_u', 'receipt', s2, 300, '[]'::jsonb);
  return next is(tests.ppay_bal(c, s2), -300.00, 'two returns of 300 and a refund of 300 on account: he owes us 300');
  e := tests.inv_err(format($q$select tests.ppay_vch(%L::jsonb, 'acc_u', 'receipt', %L, 600, %L::jsonb)$q$, r, s2, jsonb_build_array(
         jsonb_build_object('document_type', 'purchase_return', 'document_id', x ->> 'id', 'amount', 300),
         jsonb_build_object('document_type', 'purchase_return', 'document_id', x2 ->> 'id', 'amount', 300))));
  return next is(e -> 'detail' -> 'errors', '[{"code":"exceeds_open","open":300,"field":"allocations","document_type":"purchase_return"}]'::jsonb,
                 'm2: two returns of 300 in one receipt exceed his balance of 300 together (exceeds_open {open:300})');
  v := tests.ppay_vch(r, 'acc_u', 'receipt', s2, 300, jsonb_build_array(jsonb_build_object('document_type', 'purchase_return', 'document_id', x2 ->> 'id', 'amount', 300)));
  return next is(tests.ppay_bal(c, s2), 0.00, '... one of them for 300 posts: he is settled');
  -- m3: the customer side is unchanged: a customer receipt naming a sales invoice posts; naming a purchase invoice is party_mismatch
  perform tests.as_user(tests.tr_k(r, 'user'));
  si := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 500)),
          jsonb_build_array(tests.sinv_p('credit', 500)), jsonb_build_object('customer_id', r ->> 'cc')));
  perform tests.sinv_post(r, 'user', si);
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  v := (public.voucher_save_draft(c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box', 'party_type', 'customer', 'party_id', r ->> 'cc',
          'amount', 500, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'sales_invoice', 'document_id', si, 'amount', 500)))) ->> 'id')::uuid;
  perform public.voucher_post(c, v);
  return next is((select count(*)::int from public.voucher_allocations where voucher_id = v and document_type = 'sales_invoice' and amount = 500), 1,
                 'm3: a customer receipt naming a sales invoice still posts (the customer path is unchanged)');
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('type', 'receipt', 'cash_account_id', r ->> 'box',
         'party_type', 'customer', 'party_id', r ->> 'cc', 'amount', 100, 'allocations', jsonb_build_array(
           jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 100)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"allocations","line":1,"code":"party_mismatch"}]', 'm3: ... and naming a purchase invoice is party_mismatch');
  return query select * from tests.ppay_ties(c, 'spay_08: ');
end $$;

-- ------------------------------------------------------------------ spay_09 carry 4: the narrowed opening undo
create or replace function tests.test_spay_09_opening_undo()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay09@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد افتتاحي'); s2 uuid := tests.ppay_sup(r, 'مورد ثان');
  op jsonb; op2 jsonb; i jsonb; e jsonb; u jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  op := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s, 'branch_id', r ->> 'main',
          'lines', jsonb_build_array(jsonb_build_object('amount', 500))));
  op2 := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s2, 'branch_id', r ->> 'main',
          'lines', jsonb_build_array(jsonb_build_object('amount', 500))));
  i := tests.ppay_inv(r, s, 10, 100);
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 1000, 'allocations', jsonb_build_array(
            jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 1000))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  u := public.supplier_opening_undo(c, (op ->> 'id')::uuid, 'رصيد خاطئ');
  return next is(u ->> 'status', 'undone', 'a payment allocated to an invoice no longer blocks the undo of the untouched opening');
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s2, 'cash_account_id', r ->> 'box', 'amount', 100));
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.supplier_opening_undo(%L, %L, 'x')$q$, c, op2 ->> 'id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"opening_id","code":"not_reversible","reason":"paid"}]'::jsonb,
                 'a payment on account was applied to the opening: not reversible');
  return query select * from tests.ppay_ties(c, 'spay_09: ');
end $$;

-- ------------------------------------------------------------------ apag_01 the aging = the statements = 2111 per currency
create or replace function tests.test_apag_01_ties()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('apag01@x.test'); c uuid := tests.tr_k(r, 'company'); s1 uuid := tests.tr_k(r, 's1'); s2 uuid := tests.tr_k(r, 's2');
  sa uuid := tests.ppay_sup(r, 'مورد مقدم'); a jsonb; t jsonb; td date := (r ->> 'today')::date; it jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s1, 'branch_id', r ->> 'main',
            'lines', jsonb_build_array(jsonb_build_object('amount', 400, 'due_date', td - 45), jsonb_build_object('amount', 300, 'due_date', td + 5))));
  perform tests.ppay_inv(r, s1, 10, 100);
  perform tests.ppay_inv(r, s2, 10, 10, '{"exchange_rate": 2600}'::jsonb);
  perform tests.ppay_inv(r, s2, 1, 10, '{"exchange_rate": 2600}'::jsonb);
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s1, 'cash_account_id', r ->> 'box', 'amount', 100));
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s2, 'cash_account_id', r ->> 'usdbox', 'amount', 30));
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', sa, 'cash_account_id', r ->> 'box', 'amount', 250, 'allocations', '[]'::jsonb));
  perform tests.as_user(tests.tr_k(r, 'user'));
  a := public.report_ap_aging(c, '{}');
  select jsonb_object_agg(x ->> 'supplier_id', (public.supplier_statement(c, (x ->> 'supplier_id')::uuid) ->> 'closing_balance')::numeric)
    into t from jsonb_array_elements(a -> 'rows') x;
  return next is((select count(*)::int from jsonb_array_elements(a -> 'rows') x
                   where (x ->> 'balance')::numeric <> tests.ppay_bal(c, (x ->> 'supplier_id')::uuid)
                      or (x ->> 'balance')::numeric <> (t ->> (x ->> 'supplier_id'))::numeric
                      or (x ->> 'not_due')::numeric + (x ->> 'overdue')::numeric - (x ->> 'advance')::numeric <> (x ->> 'balance')::numeric), 0,
                 'every row: balance = his ledger = his statement = not_due + overdue - advance');
  return next is((select jsonb_object_agg(x ->> 'supplier_id', (x ->> 'balance')::numeric) from jsonb_array_elements(a -> 'rows') x),
                 jsonb_build_object(s1, 1600, s2, 80, sa, -250), 's1 owes 1,600 (700 opening + 1,000 - 100), s2 80 USD, the advance -250');
  for t in select x from jsonb_array_elements(a -> 'totals') x loop
    return next is((t ->> 'balance')::numeric,
                   (select coalesce(sum(case when t ->> 'currency' = 'SDG' then l.credit - l.debit when l.currency = 'USD' and l.credit > 0 then l.amount_currency
                                             when l.currency = 'USD' then -l.amount_currency else 0 end), 0)
                      from public.journal_lines l join public.accounts ac on ac.company_id = l.company_id and ac.id = l.account_id
                      join public.suppliers s on s.company_id = l.company_id and s.id = l.party_id
                     where l.company_id = c and ac.system_key = 'ap' and s.currency = t ->> 'currency'),
                   'the total in ' || (t ->> 'currency') || ' = the 2111 balance of its suppliers in that currency');
  end loop;
  perform tests.as_user(tests.tr_k(r, 'user'));
  a := public.report_ap_aging(c, jsonb_build_object('supplier_id', s1));
  it := a -> 'rows' -> 0 -> 'items';
  return next is(((a -> 'rows' -> 0 ->> 'd31_60')::numeric, (it -> 0 ->> 'days_past_due')::int, (it -> 0 ->> 'source_type')),
                 (300::numeric, 45, 'supplier_opening'::text), 'the opening line due 45 days ago (400, 100 paid) sits in d31_60');
  return next is((select count(*)::int from jsonb_array_elements(it) x
                   where (x ->> 'days_past_due')::int <> td - coalesce((x ->> 'due_date')::date, (x ->> 'doc_date')::date)), 0,
                 'days past due = today - the due date for every item');
  return next is(((a -> 'rows' -> 0 ->> 'due_7d')::numeric), 600.00, 'due within 7 days: the overdue 300 and the 300 due in 5 days');
  return query select * from tests.ppay_ties(c, 'apag_01: ');
end $$;

-- ------------------------------------------------------------------ apag_02 totals_only = the full totals for a branch-scoped member
create or replace function tests.test_apag_02_totals_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('apag02@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1');
  f jsonb; t jsonb; o jsonb; e jsonb;
begin
  perform tests.ppay_inv(r, s, 10, 100);
  perform tests.ppay_inv(r, s, 3, 100, '{}'::jsonb, 'wb');
  perform tests.ppay_inv(r, tests.tr_k(r, 's2'), 2, 10, '{}'::jsonb, 'wb');
  perform tests.ppay_pay(r, 'accb_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'boxb', 'amount', 50));
  perform tests.as_user(tests.tr_k(r, 'accb_u'));
  f := public.report_ap_aging(c, '{}');
  t := public.report_ap_aging(c, '{"totals_only": true}');
  return next is(((t ->> 'branch_scoped')::boolean, t -> 'rows', t -> 'totals'), (true, '[]'::jsonb, f -> 'totals'),
                 'totals_only: no rows and exactly the full totals of the B accountant');
  return next is((f -> 'totals' -> 0 ->> 'balance')::numeric, 250.00, 'his SDG total is B''s only (300 - 50)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.report_ap_aging(c, '{"totals_only": true}');
  return next is(((o ->> 'branch_scoped')::boolean, (o -> 'totals' -> 0 ->> 'balance')::numeric), (false, 1250::numeric), 'the owner''s total: the company');
  perform tests.as_user(tests.tr_k(r, 'accb_u'));
  e := tests.inv_err(format($q$select public.report_ap_aging(%L, %L::jsonb)$q$, c, jsonb_build_object('totals_only', true, 'supplier_id', s)));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"totals_only","code":"invalid"}]', 'totals_only with a supplier: invalid');
  e := tests.inv_err(format($q$select public.report_ap_aging(%L, '{"x": 1}'::jsonb)$q$, c));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"filters","code":"unknown_key","key":"x"}]', 'an unknown key');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  e := tests.inv_err(format($q$select public.report_ap_aging(%L, '{}'::jsonb)$q$, c));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.payment.post', 'a branch manager reads no AP aging');
  return query select * from tests.ppay_ties(c, 'apag_02: ');
end $$;

-- ------------------------------------------------------------------ psum_01 the purchases summary
create or replace function tests.test_psum_01_summary()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('psum01@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.tr_k(r, 's1');
  i jsonb; g jsonb; e jsonb; v_k text;
begin
  i := tests.ppay_inv(r, s, 10, 100);
  perform tests.ppay_inv(r, tests.tr_k(r, 's2'), 2, 10, '{"exchange_rate": 2600}'::jsonb);
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_return_post(c, jsonb_build_object('invoice_id', i ->> 'id', 'lines', jsonb_build_array(
            jsonb_build_object('original_line_id', i -> 'lines' -> 0 ->> 'line_id', 'qty', 1))), gen_random_uuid());
  foreach v_k in array array['supplier', 'item', 'day'] loop
    g := public.report_purchases_summary(c, jsonb_build_object('group_by', v_k));
    return next is(g -> 'totals', '{"net": 52900.00, "returns": 100.00, "invoices": 2, "purchases": 53000.00}'::jsonb,
                   v_k || ': totals = the documents (1,000 + 20 USD x 2,600 - a return of 100)');
    return next is((select sum((x ->> 'net')::numeric) from jsonb_array_elements(g -> 'rows') x), 52900.00, v_k || ': the rows add up to the net');
  end loop;
  g := public.report_purchases_summary(c, '{"group_by": "item"}');
  return next is(((g -> 'rows' -> 0 ->> 'qty')::numeric, g -> 'rows' -> 0 ->> 'code'), (11::numeric, 'A1'::text), 'item: base quantity bought - returned, and its code');
  g := public.report_purchases_summary(c, jsonb_build_object('group_by', 'supplier', 'supplier_id', s));
  return next is((jsonb_array_length(g -> 'rows'), (g -> 'totals' ->> 'net')::numeric), (1, 900::numeric), 'filtered by supplier');
  e := tests.inv_err(format($q$select public.report_purchases_summary(%L, '{"group_by": "branch", "x": 1}'::jsonb)$q$, c));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"group_by","code":"invalid"}]', 'group_by: supplier | item | day');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.report_purchases_summary(%L, '{}'::jsonb)$q$, c));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view', 'a cashier reads no purchase figure');
  return query select * from tests.ppay_ties(c, 'psum_01: ');
end $$;

-- ------------------------------------------------------------------ dash_01 the owner dashboard
create or replace function tests.test_dash_01_dashboard()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('dash01@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; d jsonb;
begin
  i := tests.ppay_inv(r, tests.tr_k(r, 's1'), 10, 100);
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := public.report_owner_dashboard(c, '{}');
  return next ok(d -> 'recent' @> jsonb_build_array(jsonb_build_object('kind', 'purchase_invoice', 'id', i ->> 'id', 'amount', 1000)),
                 'the owner''s latest operations include the purchase invoice');
  return next is(d -> 'payables_due_7d', '[{"amount": 0, "balance": 1000.00, "overdue": 0, "currency": "SDG", "suppliers": 1}]'::jsonb,
                 'payables_due_7d per currency (30 days terms: nothing due within 7 days)');
  return next ok(d ? 'payables', 'payables is still there');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  d := public.report_owner_dashboard(c, '{}');
  return next ok(not (d ? 'payables') and not (d ? 'payables_due_7d'), 'a cashier sees no payables');
  return next ok(not coalesce(d -> 'recent' @> '[{"kind": "purchase_invoice"}]', false), '... nor the purchase in the latest operations');
  return query select * from tests.ppay_ties(c, 'dash_01: ');
end $$;

-- ------------------------------------------------------------------ spay_10 (fix round 1 m1) the generic voucher path and purchase documents
create or replace function tests.test_spay_10_generic_path_rights()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay10@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد المسار العام');
  i jsonb; ib jsonb; e jsonb; d uuid; pl jsonb;
begin
  i := tests.ppay_inv(r, s, 10, 100);
  ib := tests.ppay_inv(r, s, 2, 100, '{}'::jsonb, 'wb');
  pl := jsonb_build_object('type', 'payment', 'cash_account_id', r ->> 'box', 'party_type', 'supplier', 'party_id', s, 'amount', 100,
          'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 100)));
  -- a draft saved by the owner, then the accountant's role loses purchases.payment.post: he may no longer post it, nor save one
  perform tests.as_user(tests.tr_k(r, 'user'));
  d := (public.voucher_save_draft(c, pl) ->> 'id')::uuid;
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'purchases.payment.post', false);
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  e := tests.inv_err(format($q$select public.voucher_post(%L, %L)$q$, c, d));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.payment.post',
                 'voucher_post of a draft naming a purchase invoice needs purchases.payment.post');
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, pl));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:purchases.payment.post', '... and so does voucher_save_draft');
  return next ok(tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, pl - 'allocations')) is null,
                 'a supplier payment voucher without allocations needs only the cash right');
  -- with purchases.payment.post back but without inventory.cost.view (q8)
  perform tests.as_postgres();
  update public.company_role_overrides set granted = true where company_id = c and role_code = 'accountant' and permission = 'purchases.payment.post';
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'accountant', 'inventory.cost.view', false);
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, pl));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view', '... and inventory.cost.view');
  -- the document's branch: the B accountant (rights restored) names a MAIN invoice from a B box
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and role_code = 'accountant';
  perform tests.as_user(tests.tr_k(r, 'accb_u'));
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, pl || jsonb_build_object('cash_account_id', r ->> 'boxb')));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the B accountant cannot name a MAIN invoice through the voucher screen');
  e := tests.inv_err(format($q$select public.voucher_save_draft(%L, %L::jsonb)$q$, c, pl || jsonb_build_object('cash_account_id', r ->> 'boxb',
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', ib ->> 'id', 'amount', 100)))));
  return next ok(e is null, '... and names a B invoice');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  perform public.voucher_post(c, d);
  return next is(tests.ppay_owed(c, s, (i ->> 'id')::uuid), 900.00, 'with the rights the owner''s draft posts');
  return query select * from tests.ppay_ties(c, 'spay_10: ');
end $$;

-- ------------------------------------------------------------------ spay_11 (final fix wave A1) supplier_payment_post and cost.view
create or replace function tests.test_spay_11_payment_needs_cost_view()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('spay11@x.test'); c uuid := tests.tr_k(r, 'company'); s uuid := tests.ppay_sup(r, 'مورد التكلفة');
  i jsonb; e jsonb; p1 jsonb; pl jsonb; q uuid := gen_random_uuid(); n int;
begin
  i := tests.ppay_inv(r, s, 10, 100);
  pl := jsonb_build_object('request_id', q, 'supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 300,
          'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 300)));
  p1 := tests.ppay_pay(r, 'acc_u', pl);
  return next is(p1 -> 'allocations' -> 0 ->> 'document_id', i ->> 'id', 'with inventory.cost.view the accountant pays the invoice');
  -- the accountant keeps purchases.payment.post but loses inventory.cost.view and every other right that reads vouchers
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted)
  select c, 'accountant', p, false from unnest(array['inventory.cost.view', 'cash.vouchers.post', 'cash.expense.post', 'reports.profit.view']) p;
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 100));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view',
                 'without inventory.cost.view a supplier payment is refused (its plan names purchase invoices and their amounts)');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', r ->> 'box', 'amount', 100000,
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'purchase_invoice', 'document_id', i ->> 'id', 'amount', 100000))));
  return next ok(e ->> 'code' = 'INSUFFICIENT_PERMISSION' and e::text !~ '"open"', '... before any exceeds_open {open} is judged');
  -- final fix wave 2: no box (missing, then garbled) and a supplier_credit line: still the cost refusal, never exceeds_open {open}
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'amount', 100000,
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', gen_random_uuid(), 'amount', 100000))));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view',
                 'without a box the payment is refused for cost view too');
  e := tests.ppay_err(r, 'acc_u', jsonb_build_object('supplier_id', s, 'cash_account_id', 'not-a-uuid', 'amount', 100000,
         'allocations', jsonb_build_array(jsonb_build_object('document_type', 'supplier_credit', 'document_id', gen_random_uuid(), 'amount', 100000))));
  return next ok(e ->> 'code' = 'INSUFFICIENT_PERMISSION' and e::text !~ '"open"', '... and with a garbled box, before any exceeds_open {open}');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  e := tests.inv_err(format($q$select public.supplier_payment_post(%L, %L::jsonb)$q$, c, pl));
  return next is((e ->> 'code') || ':' || (e -> 'detail' ->> 'permission'), 'INSUFFICIENT_PERMISSION:inventory.cost.view',
                 'his own earlier request replayed is refused too (the stored result lists the invoices)');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  select count(*) into n from public.voucher_allocations a where a.company_id = c and a.voucher_id = (p1 ->> 'id')::uuid;
  return next is(n, 0, 'voucher_allocations_select: purchases.payment.post without inventory.cost.view reads no allocation to a purchase invoice');
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and role_code = 'accountant' and permission = 'inventory.cost.view';
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  select count(*) into n from public.voucher_allocations a where a.company_id = c and a.voucher_id = (p1 ->> 'id')::uuid;
  return next is(n, 1, '... and with inventory.cost.view back he reads it (through purchases.payment.post alone)');
  return next is(tests.ppay_pay(r, 'acc_u', pl) ->> 'replayed', 'true', '... and his request replays');
  return query select * from tests.ppay_ties(c, 'spay_11: ');
end $$;
