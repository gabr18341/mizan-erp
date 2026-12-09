-- T004 fix wave 2 (ext-review-E2): the POS server after the review. One test per finding: C1 one ordered batch (an offline shift handover), C2 the cashier
-- is the uploader and a device approval is always reviewed, C3 the separate offline POS PIN, I1/M2 duplicates, I2 late sales into a closed or unknown shift,
-- I3 drawer movements in the books and cash refunds in the expected cash, I4 the terminal's last number, I5 the device rate and a tax-explained total,
-- I6 a price override without the right, I7 what a resolver may change, I8 a stock batch of 50 x 5 batch-tracked lines, I9 device times and the
-- stock-count date, I10 the rest (R54, expired batch, stopped warehouse, other-branch / inactive customer, COGS and discount legs, rate limits, deleted items).
-- The concurrent resend of one batch (I1) and two terminals locking items in opposite orders (I8) are in scripts/db-concurrency.sh section 24.
-- Helpers: sync.test.sql (tests.pos_*), shifts.test.sql (tests.pos_shift), invoices.test.sql (tests.sinv_*), transfers.test.sql (tests.tr_*).

create or replace function tests.pos_close(p_shift jsonb, p_counted numeric)
returns jsonb language sql immutable as $$
  select jsonb_build_object('shift_client_uuid', p_shift ->> 'client_uuid', 'closed_at', p_shift -> 'opened_at', 'counted_cash', p_counted) $$;

create or replace function tests.pos_move(p_shift jsonb, p_kind text, p_amount numeric, p_counter uuid)
returns jsonb language sql as $$
  select jsonb_build_object('client_uuid', gen_random_uuid(), 'shift_client_uuid', p_shift ->> 'client_uuid', 'kind', p_kind, 'amount', p_amount,
                            'counter_account_id', p_counter, 'created_at', p_shift -> 'opened_at') $$;

-- the review codes of an invoice's review issue, sorted
create or replace function tests.pos_rv(p_inv jsonb)
returns text language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select coalesce(string_agg(w ->> 'code', ' ' order by w ->> 'code' collate "C"), '')
            from public.sync_issues i, jsonb_array_elements(i.error_detail -> 'warnings') w
           where i.client_uuid = (p_inv ->> 'client_uuid')::uuid and i.kind = 'review');
end $$;

-- ------------------------------------------------------------------ C1: an offline shift handover in ONE batch, processed in the device's order
create or replace function tests.test_pos_fx_01_handover_one_batch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx01@x.test'); c uuid := tests.tr_k(r, 'company'); s1 jsonb; s2 jsonb; i1 jsonb; i2 jsonb; i3 jsonb; b jsonb; o jsonb;
begin
  s1 := tests.pos_shift(r, 't1', 1000);
  s2 := tests.pos_shift(r, 't1', 500);
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 2000)), 2000, null, jsonb_build_object('shift_client_uuid', s1 ->> 'client_uuid'));
  i2 := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 3000)), 3000, null, jsonb_build_object('shift_client_uuid', s2 ->> 'client_uuid'));
  i3 := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 4000)), 4000, null, jsonb_build_object('shift_client_uuid', s2 ->> 'client_uuid'));
  -- cashier A closes S1, B (here the same member) opens S2 on the same terminal, sells, takes 700 out for an expense, closes S2: all offline, one upload
  b := tests.pos_seq('shift', s1, 'invoice', i1, 'shift_close', tests.pos_close(s1, 3000), 'shift', s2, 'invoice', i2, 'invoice', i3,
                     'cash_movement', tests.pos_move(s2, 'out', 700, tests.tr_k(r, 'exp')), 'shift_close', tests.pos_close(s2, 6800));
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'posted posted posted posted posted posted posted posted', 'the handover batch posts every document in its order');
  return next is(o -> 'results' -> 3 ->> 'kind' || ':' || (o -> 'results' -> 3 ->> 'seq'), 'shift:4', 'each result names its kind and seq');
  perform tests.as_postgres();
  return next is((select string_agg(status || ':' || expected_cash::text || ':' || counted_cash::text, ' ' order by opening_cash desc) from public.pos_shifts
                   where id in ((s1 ->> 'client_uuid')::uuid, (s2 ->> 'client_uuid')::uuid)), 'closed:3000.00:3000.00 closed:6800.00:6800.00',
                 'S1 expected 1,000 + 2,000; S2 expected 500 + 3,000 + 4,000 - 700: both exact');
  return next is((select count(*)::int from public.sales_invoices where shift_id = (s2 ->> 'client_uuid')::uuid), 2, 'the S2 sales belong to S2');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'pos_shift'), 0, 'no fictitious over / short');
  return next is((select count(*)::int from public.sync_issues where company_id = c), 0, 'no issue');
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'duplicate duplicate duplicate duplicate duplicate duplicate duplicate duplicate', 'the same batch again: all duplicates');
end $$;

-- ------------------------------------------------------------------ C2: the cashier is the uploader; device approvals are reviewed
create or replace function tests.test_pos_fx_02_cashier_and_approver()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx02@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; e jsonb;
begin
  -- a cashier names the branch manager as the cashier (to borrow the manager's discount right): refused
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('cashier_member_id', r ->> 'mgr_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'CASHIER_NOT_UPLOADER', 'a cashier cannot upload an invoice in the manager''s name');
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('shifts', jsonb_build_array(tests.pos_shift(r, 't1', 0, jsonb_build_object('cashier_member_id', r ->> 'mgr_m')))));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'CASHIER_NOT_UPLOADER', '... nor a shift');
  -- the cashier names itself as approver without the right: unapproved, never self-approved
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('approver_member_id', r ->> 'cash_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(tests.pos_rv(i), 'DISCOUNT_UNAPPROVED', 'the cashier as its own approver without the right: DISCOUNT_UNAPPROVED');
  -- a supervisor (pos.sync.resolve) uploads the cashier's queue: posted, the cashier stays the cashier, the audit names the uploader
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000);
  o := tests.pos_sync(r, 'user', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(tests.pos_st(o), 'posted', 'the owner uploads a cashier''s invoice: posted');
  perform tests.as_postgres();
  return next is((select cashier_member_id from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), tests.tr_k(r, 'cash_m'), '... the cashier is kept');
  return next is((select (new_data ->> 'uploader_member_id')::uuid from audit.log where action = 'sales_invoice_post' and record_id = (i ->> 'client_uuid')::uuid),
                 tests.tr_k(r, 'owner_m'), '... and the audit records the uploader');
  -- a supervisor cannot make a member without pos.use at the branch the cashier (cross-branch storekeeper)
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000, null, jsonb_build_object('cashier_member_id', r ->> 'kb_m'));
  o := tests.pos_sync(r, 'user', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'CASHIER_NOT_ALLOWED', 'a cashier without pos.use at the branch: CASHIER_NOT_ALLOWED');
  -- a branch-B manager cannot upload for a MAIN terminal
  e := tests.pos_serr(r, 'bm_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of another branch cannot sync this terminal');
  -- the credit customer of another branch only; an inactive customer
  perform tests.as_postgres();
  update public.customers set all_branches = false where id = tests.tr_k(r, 'cc');
  insert into public.customer_branches (company_id, customer_id, branch_id) values (c, tests.tr_k(r, 'cc'), tests.tr_k(r, 'b'));
  i := tests.pos_inv(r, 't1', 5, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000,
                     jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 1000, 'currency', 'SDG')), jsonb_build_object('customer_id', r ->> 'cc'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next ok(o -> 'results' -> 0 ->> 'status' = 'rejected' and o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"customer_id","code":"branch_not_allowed"}]',
                 'a customer of another branch: rejected (customer_id/branch_not_allowed)');
  perform tests.as_postgres();
  update public.customers set all_branches = true, is_active = false where id = tests.tr_k(r, 'cc');
  i := tests.pos_inv(r, 't1', 6, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000,
                     jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 1000, 'currency', 'SDG')), jsonb_build_object('customer_id', r ->> 'cc'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next ok(o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"customer_id","code":"inactive"}]', 'an inactive customer: rejected (customer_id/inactive)');
  -- a credit sale over the limit approved on the device by the owner (sales.credit.override, POS PIN set): CREDIT_DEVICE_APPROVED review
  perform tests.as_postgres();
  update public.customers set is_active = true where id = tests.tr_k(r, 'cc');
  perform tests.pos_pin(r, 'user', '9753');
  i := tests.pos_inv(r, 't1', 7, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 150000)), 150000,
                     jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 150000, 'currency', 'SDG')),
                     jsonb_build_object('customer_id', r ->> 'cc', 'approver_member_id', r ->> 'owner_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:CREDIT_DEVICE_APPROVED', 'credit over the limit approved by a device PIN: posted and reviewed');
end $$;

-- ------------------------------------------------------------------ C3: the offline POS PIN
create or replace function tests.test_pos_fx_03_pos_pin()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx03@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; v_h text; k int; v_n int := 0;
  v_ctx jsonb := jsonb_build_object('type', 'sales_invoice', 'id', gen_random_uuid()::text);
begin
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.pos_pin_set(%L, '12')$q$, c)) -> 'detail' -> 'errors', '[{"field":"pin","code":"invalid"}]'::jsonb,
                 'a POS PIN is 4-6 digits');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(tests.inv_err(format($q$select public.pos_pin_set(%L, '4321')$q$, c)) -> 'detail' -> 'errors', '[{"field":"pin","code":"same_as_approval_pin"}]'::jsonb,
                 'the POS PIN may not be the approval PIN');
  o := tests.pos_pin(r, 'mgr_u', '2468');
  return next is(o, '{"ok": true, "has_pos_pin": true}'::jsonb, 'the manager sets a POS PIN');
  perform tests.as_postgres();
  select pos_pin_hash into v_h from public.company_members where id = tests.tr_k(r, 'mgr_m');
  return next ok(v_h like '$2%' and v_h <> (select pin_hash from public.company_members where id = tests.tr_k(r, 'mgr_m')), '... stored as its own bcrypt hash');
  return next is((select new_data from audit.log where action = 'pos_pin_set' and record_id = tests.tr_k(r, 'mgr_m')), '{}'::jsonb, '... audited without the PIN or the hash');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(tests.inv_err(format($q$select public.member_set_pin(%L, '2468')$q$, c)) -> 'detail' -> 'errors', '[{"field":"pin","code":"same_as_pos_pin"}]'::jsonb,
                 'nor the approval PIN the POS PIN');
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next is((select x ->> 'pos_pin_hash' from jsonb_array_elements(o -> 'users') x where x ->> 'member_id' = r ->> 'mgr_m'), v_h, 'the device receives the POS PIN hash');
  return next ok(o::text !~ '"pin_hash"' and not exists (select 1 from jsonb_array_elements(o -> 'users') x where x ->> 'member_id' = r ->> 'owner_m' and x ? 'pos_pin_hash'),
                 '... and never the approval PIN hash; a member without a POS PIN has none');
  -- the POS PIN never opens a server approval
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(public.approval_request_v2(c, tests.tr_k(r, 'mgr_m'), '2468', 'sales.discount.approve', v_ctx) ->> 'code', 'INVALID_APPROVER',
                 'approval_request_v2 with the POS PIN: INVALID_APPROVER');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((public.approval_request_v2(c, tests.tr_k(r, 'mgr_m'), '4321', 'sales.discount.approve', v_ctx) ->> 'ok')::boolean, true,
                 '... the approval PIN still works');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(tests.inv_err(format($q$select public.pos_pin_set(%L, '1357')$q$, c)) ->> 'code', 'INSUFFICIENT_PERMISSION', 'pos.use is required');
  o := tests.pos_pin(r, 'mgr_u', null);
  perform tests.as_postgres();
  return next is((select pos_pin_hash from public.company_members where id = tests.tr_k(r, 'mgr_m')), null, 'a null PIN clears it');
  return next ok(exists (select 1 from audit.log where action = 'pos_pin_cleared' and record_id = tests.tr_k(r, 'mgr_m')), '... audited');
  -- 5 per user per hour, through the request hook
  perform set_config('request.method', 'POST', true);
  perform set_config('request.path', '/rpc/pos_pin_set', true);
  perform set_config('request.headers', '{"content-length":"80"}', true);
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  for k in 1 .. 6 loop
    begin
      perform private.check_request();
    exception when sqlstate 'PT429' then
      v_n := k;
    end;
  end loop;
  perform set_config('request.path', '', true);
  perform set_config('request.method', '', true);
  perform tests.as_postgres();
  return next is(v_n, 6, 'the 6th pos_pin_set within the hour: RATE_LIMITED');
end $$;

-- ------------------------------------------------------------------ I1 / M2: duplicates in a batch, an id of another terminal
create or replace function tests.test_pos_fx_04_duplicates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx04@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb;
begin
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i, 'invoice', i));
  return next is(tests.pos_st(o), 'posted duplicate', 'the same invoice twice in one batch: posted, then duplicate');
  return next is(o -> 'results' -> 1 ->> 'id', i ->> 'client_uuid', '... the duplicate answers with the posted id');
  o := tests.pos_sync(r, 'cash_u', 't2', tests.pos_seq('invoice', i || jsonb_build_object('number', 'MAIN2-000001')));
  return next is(o -> 'results' -> 0 ->> 'status' || ':' || (o -> 'results' -> 0 ->> 'error_code'), 'rejected:CLIENT_UUID_CONFLICT',
                 'the id of another terminal''s invoice is never a duplicate: CLIENT_UUID_CONFLICT');
  return next ok(not (o -> 'results' -> 0 ? 'number'), '... and the other invoice''s number is not disclosed');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where company_id = c and origin = 'pos'), 1, 'one invoice');
end $$;

-- ------------------------------------------------------------------ I2: a sale into a closed shift, an unknown shift
create or replace function tests.test_pos_fx_05_late_shift()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx05@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; i jsonb; o jsonb; v_cash uuid;
begin
  v_cash := (select account_id from public.cash_accounts where id = tests.tr_k(r, 'box'));
  s := tests.pos_shift(r, 't1', 1000);
  -- the close arrives first (the sale of 2,000 was rejected, or still on the device): counted 3,000 = 1,000 + the sale => over 2,000
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'shift_close', tests.pos_close(s, 3000)));
  perform tests.as_postgres();
  return next is(tests.sinv_lines((select over_short_entry_id from public.pos_shifts where id = (s ->> 'client_uuid')::uuid)), 'cash:D:2000 cash_over_short:C:2000',
                 'the close without the sale: an overage of 2,000');
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 2000)), 2000, null, jsonb_build_object('shift_client_uuid', s ->> 'client_uuid'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:SHIFT_CLOSED', 'the late sale posts, reviewed SHIFT_CLOSED');
  perform tests.as_postgres();
  return next is(tests.sinv_lines((o -> 'results' -> 0 ->> 'late_cash_entry_id')::uuid), 'cash:C:2000 cash_over_short:D:2000',
                 '... its cash is reversed out of cash over/short');
  return next is((select round(sum(l.debit - l.credit), 2) from public.journal_lines l where l.company_id = c and l.account_id = v_cash), 2000.00,
                 '... so the drawer holds the 2,000 once');
  return next is((select late_cash from public.pos_shifts where id = (s ->> 'client_uuid')::uuid), 2000.00::numeric(20, 2), '... recorded on the shift');
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 500)), 500, null, jsonb_build_object('shift_client_uuid', gen_random_uuid()));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:SHIFT_UNKNOWN', 'a sale of a shift the server does not know: posted, reviewed SHIFT_UNKNOWN');
end $$;

-- ------------------------------------------------------------------ I3: drawer movements need a counter account; cash refunds count against the drawer
create or replace function tests.test_pos_fx_06_drawer_and_refunds()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx06@x.test'); c uuid := tests.tr_k(r, 'company'); v_s uuid; s jsonb; i jsonb; o jsonb; v_inv uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  v_s := (public.pos_shift_open(c, tests.tr_k(r, 't1'), 1000) ->> 'id')::uuid;
  s := jsonb_build_object('client_uuid', v_s, 'opened_at', now());
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 2, 2500)), 5000, null, jsonb_build_object('shift_client_uuid', v_s));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i,
         'cash_movement', tests.pos_move(s, 'out', 100, null) - 'counter_account_id',
         'cash_movement', tests.pos_move(s, 'out', 100, (select id from public.accounts where company_id = c and system_key = 'ar')),
         'cash_movement', tests.pos_move(s, 'out', 100, (select account_id from public.cash_accounts where id = tests.tr_k(r, 'box')))));
  return next is(tests.pos_st(o), 'posted rejected rejected rejected', 'a drawer movement needs an allowed counter account');
  return next ok(o -> 'results' -> 1 -> 'error_detail' -> 'errors' @> '[{"field":"counter_account_id","code":"required"}]'
                 and o -> 'results' -> 2 -> 'error_detail' -> 'errors' @> '[{"field":"counter_account_id","code":"not_allowed"}]'
                 and o -> 'results' -> 3 -> 'error_detail' -> 'errors' @> '[{"field":"counter_account_id","code":"not_allowed"}]',
                 '... required; a control account or the drawer itself: not_allowed');
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next ok(o -> 'cash_counters' @> jsonb_build_array(jsonb_build_object('account_id', r ->> 'exp', 'kind', 'expense'))
                 and not (o -> 'cash_counters' @> jsonb_build_array(jsonb_build_object('account_id', (select account_id from public.cash_accounts where id = tests.tr_k(r, 'box'))))),
                 'the bootstrap lists the allowed counter accounts (not the drawer)');
  -- a cash refund of 1,500 paid from the drawer box while the shift is open (sales_return_post), and one before the shift (not counted)
  perform tests.as_postgres();
  insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base, created_at)
  values (c, tests.tr_k(r, 'main'), 'sales_return', gen_random_uuid(), 1, 'cash', tests.tr_k(r, 'box'), 'SDG', 999, 1, 999, now() - interval '1 day');
  v_inv := (i ->> 'client_uuid')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_return_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v_inv,
            'lines', jsonb_build_array(jsonb_build_object('original_line_id', (select id from public.sales_invoice_lines where invoice_id = v_inv), 'qty', 1)),
            'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 2500, 'currency', 'SDG'))), null);
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.pos_shift_close(c, v_s, 3500);
  return next is(o ->> 'refund_cash' || ':' || (o ->> 'expected_cash') || ':' || (o ->> 'difference'), '2500.00:3500.00:0.00',
                 'expected = 1,000 + 5,000 - the 2,500 refunded from the drawer during the shift: no fictitious shortage');
end $$;

-- ------------------------------------------------------------------ I4: the terminal's last number
create or replace function tests.test_pos_fx_07_last_number()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx07@x.test'); o jsonb;
begin
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq(
         'invoice', tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100),
         'invoice', tests.pos_inv(r, 't1', 12, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100),
         'invoice', tests.pos_inv(r, 't1', 15, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 100)), 100)));
  return next is(tests.pos_st(o), 'posted posted rejected', 'two posted, one waiting in an issue');
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next is((o -> 'terminal' ->> 'last_number')::bigint, 15::bigint, 'bootstrap: last_number = the highest of the terminal (an open rejected one included)');
  o := tests.pos_boot(r, 'cash_u', 't2');
  return next is((o -> 'terminal' ->> 'last_number')::bigint, 0::bigint, '... 0 for a terminal with none');
end $$;

-- ------------------------------------------------------------------ I5: the device rate; a total that differs by tax
create or replace function tests.test_pos_fx_08_rate_and_tax()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx08@x.test'); c uuid := tests.tr_k(r, 'company'); v_usd uuid; v_tax uuid; i jsonb; o jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_usd := (public.item_upsert(c, tests.inv_item('USD1', tests.tr_k(r, 'piece'), '{"kind":"service","price_currency":"USD"}'::jsonb)) ->> 'id')::uuid;
  perform tests.as_postgres();
  insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price)
  select c, l.id, u.item_id, u.id, 10 from public.price_lists l join public.item_units u on u.company_id = l.company_id
   where l.company_id = c and l.is_default and u.item_id = v_usd;
  delete from public.company_role_overrides where company_id = c and role_code = 'cashier' and permission = 'pos.price.override';
  -- the rate rose to 3,000 after the device's last delta (2,650): the device sold at 26,500 and took 10 USD
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 3000);
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(v_usd, 1, 26500)), 26500,
                     jsonb_build_array(jsonb_build_object('method', 'cash_usd', 'amount', 10, 'currency', 'USD')),
                     jsonb_build_object('rate_used', jsonb_build_object('USD', '2650')));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:', 'a sale at the device rate in force 48 h back: posted, nothing to review (no false discount, no price override)');
  perform tests.as_postgres();
  return next is((select rate::text || ':' || amount_base::text || ':' || change_amount::text from public.document_payments where document_id = (i ->> 'client_uuid')::uuid),
                 '2650.00000000:26500.00:0.00', '... the dollars valued at the device rate: no change the cashier never gave');
  return next is((select list_price from public.sales_invoice_lines where invoice_id = (i ->> 'client_uuid')::uuid), 26500.0000::numeric(20, 4), '... the list price at the device rate');
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(v_usd, 1, 20000)), 20000, null, jsonb_build_object('rate_used', jsonb_build_object('USD', 2000)));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:RATE_OUT_OF_RANGE', 'a rate the company never had: posted at it, reviewed RATE_OUT_OF_RANGE');
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(v_usd, 1, 1)), 1, null, jsonb_build_object('rate_used', jsonb_build_object('USD', 'x')));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next ok(o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"rate_used","code":"invalid"}]', 'a malformed rate_used: rejected');

  -- a tax added to the item after the device sold it: the device total (no tax) posts with its own figures, reviewed TOTAL_MISMATCH
  perform tests.as_postgres();
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'cashier', 'pos.price.override', true);
  insert into public.taxes (company_id, name_ar, rate, is_inclusive) values (c, 'ضريبة 10', 10, false) returning id into v_tax;
  update public.items set tax_id = v_tax where id = tests.tr_k(r, 'sv');
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 2, 500, '{"tax_amount": 0, "line_total": 1000}'::jsonb)), 1000);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:TOTAL_MISMATCH', 'a total that differs by a tax the device did not know: posted, reviewed TOTAL_MISMATCH');
  perform tests.as_postgres();
  return next is((select total::text || ':' || tax_total::text from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), '1000.00:0.00', '... at the device figures');
  return next is(tests.sinv_lines((select journal_entry_id from public.sales_invoices where id = (i ->> 'client_uuid')::uuid)), 'cash:D:1000 sales:C:1000', '... and its entry balances');
  -- the device used the tax (exclusive): its figures with that tax
  i := tests.pos_inv(r, 't1', 5, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, jsonb_build_object('tax_id', v_tax, 'tax_amount', 100, 'line_total', 1100))), 1100);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:', 'the same tax as the server: no mismatch, no review');
  -- a line whose own arithmetic is wrong is still refused
  i := tests.pos_inv(r, 't1', 6, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 2, 500, '{"tax_amount": 0, "line_total": 900}'::jsonb)), 900);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'TOTAL_MISMATCH', 'qty x price - discount <> the line total: rejected TOTAL_MISMATCH');
  i := tests.pos_inv(r, 't1', 7, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 2, 500)), 1000);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'TOTAL_MISMATCH', 'a mismatch without the device line figures: rejected');
end $$;

-- ------------------------------------------------------------------ I6: a price that is not the list price, without pos.price.override
create or replace function tests.test_pos_fx_09_price_override()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx09@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb;
begin
  perform tests.as_postgres();
  delete from public.company_role_overrides where company_id = c and role_code = 'cashier' and permission = 'pos.price.override';
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1)), 1);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:PRICE_OVERRIDE_UNAPPROVED', 'an item without a list price sold at 1 SDG by a cashier without the right: reviewed');
  perform tests.as_postgres();
  return next is((select error_detail -> 'warnings' -> 0 -> 'detail' -> 'lines' from public.sync_issues where client_uuid = (i ->> 'client_uuid')::uuid),
                 '[{"line": 1, "list_price": null, "unit_price": 1}]'::jsonb, '... the issue names the line');
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1)), 1);
  o := tests.pos_sync(r, 'user', 't1', tests.pos_seq('invoice', i || jsonb_build_object('cashier_member_id', r ->> 'owner_m')));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:', 'the owner (pos.price.override) sells the same: no review');
end $$;

-- ------------------------------------------------------------------ I7: what a resolver may change
create or replace function tests.test_pos_fx_10_resolver()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx10@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; v_issue uuid; s jsonb;
begin
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 4000)), 4000);
  v_issue := (tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, v_issue)) ->> 'code', 'BRANCH_OUT_OF_SCOPE',
                 'a resolver of another branch cannot touch the issue');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry', %L::jsonb)$q$, c, v_issue,
                   jsonb_set(i, '{lines,0,unit_price}', '1'))) -> 'detail' -> 'errors', '[{"field":"payload","code":"edit_not_allowed"}]'::jsonb,
                 'a resolver cannot change a price');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry', %L::jsonb)$q$, c, v_issue,
                   i || jsonb_build_object('payments', jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 4000, 'currency', 'SDG'))))) -> 'detail' -> 'errors',
                 '[{"field":"payload","code":"edit_not_allowed"}]'::jsonb, '... nor the payments');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry', %L::jsonb)$q$, c, v_issue,
                   i || jsonb_build_object('client_created_at', now() - interval '20 days'))) -> 'detail' -> 'errors',
                 '[{"field":"payload","code":"edit_not_allowed"}]'::jsonb, '... nor the date');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sync_issue_resolve(c, v_issue, 'retry', jsonb_set(i, '{lines,0,item_id}', to_jsonb(r ->> 'a')));
  return next is(o ->> 'status', 'resolved', 'the item corrected: resolved');
  perform tests.as_postgres();
  return next ok((select device_payload = i and payload -> 'lines' -> 0 ->> 'item_id' = r ->> 'a' from public.sync_issues where id = v_issue),
                 '... the device payload is kept as sent, the posted one beside it');
  -- a shift issue cannot be edited
  s := tests.pos_shift(r, 't2', 0, jsonb_build_object('cashier_member_id', r ->> 'km_m'));
  v_issue := (tests.pos_sync(r, 'user', 't2', tests.pos_seq('shift', s)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry', %L::jsonb)$q$, c, v_issue,
                   s || jsonb_build_object('cashier_member_id', r ->> 'cash_m'))) -> 'detail' -> 'errors',
                 '[{"field":"payload","code":"edit_not_allowed"}]'::jsonb, 'a shift payload cannot be edited');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.sync_issue_resolve(c, v_issue, 'discard') ->> 'status', 'discarded', '... it is discarded (no reason needed: no money)');
end $$;

-- ------------------------------------------------------------------ I8: 50 invoices x 5 batch-tracked stock lines in one request
create or replace function tests.test_pos_fx_11_stock_batch()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx11@x.test'); c uuid := tests.tr_k(r, 'company'); v_items uuid[] := '{}'; v_it uuid; k int; b jsonb; o jsonb;
  v_t0 timestamptz; v_ms numeric; v_inv uuid;
begin
  for k in 1 .. 5 loop
    v_it := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'PB' || k, true);
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), v_it, 30, 10, tests.stk_batch(c, v_it, 'L1-' || k, (now() + interval '30 days')::date));
    perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), v_it, 30, 12, tests.stk_batch(c, v_it, 'L2-' || k, (now() + interval '90 days')::date));
    v_items := v_items || v_it;
  end loop;
  b := jsonb_build_object('docs', (select jsonb_agg(jsonb_build_object('kind', 'invoice', 'seq', n, 'payload',
          tests.pos_inv(r, 't1', n, (select jsonb_agg(tests.pos_l(u.x, 1, 100) order by u.ord) from unnest(v_items) with ordinality u(x, ord)), 500)) order by n)
        from generate_series(1, 50) n));
  v_t0 := clock_timestamp();
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  v_ms := round(extract(epoch from clock_timestamp() - v_t0) * 1000);
  return next diag(format('pos_sync of 50 invoices x 5 batch-tracked stock lines (FEFO, COGS): %s ms', v_ms));
  return next is((select count(*)::int from jsonb_array_elements(o -> 'results') x where x ->> 'status' = 'posted'), 50, '50 posted');
  return next ok(v_ms < 15000, 'within the 15 s statement timeout');
  perform tests.as_postgres();
  return next is((select sum(qty) from public.stock_balances sb join public.batches bt on bt.id = sb.batch_id
                   where sb.warehouse_id = tests.tr_k(r, 'w') and sb.item_id = any (v_items) and bt.batch_no like 'L1-%'), 0::numeric,
                 'FEFO: the batches that expire first are sold out first (30 x 5)');
  return next is((select sum(qty) from public.stock_balances where warehouse_id = tests.tr_k(r, 'w') and item_id = any (v_items)), 50::numeric, '... 50 x 5 left');
  v_inv := (b -> 'docs' -> 0 -> 'payload' ->> 'client_uuid')::uuid;
  return next is(tests.sinv_lines((select cogs_entry_id from public.sales_invoices where id = v_inv)), 'cogs:D:55 inventory:C:55',
                 'a POS invoice has its own cost entry at the average cost 11 x 5 (S1)');
  return next ok(not (o::text ~* '"[a-z_]*(cost|margin|profit)[a-z_]*"'), 'no cost key in the device answer');
end $$;

-- ------------------------------------------------------------------ I9: device times, the stock-count / opening date
create or replace function tests.test_pos_fx_12_device_times()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx12@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; s jsonb; v_tz text; v_appr date; v_it uuid;
begin
  perform tests.as_postgres();
  select timezone into v_tz from public.companies where id = c;
  foreach i in array array['"infinity"', '"epoch"', '"now"', '"2026-01-01 10:00"', '"-infinity"']::jsonb[] loop
    o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice',
           tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100) || jsonb_build_object('client_created_at', i)));
    return next ok(o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"client_created_at","code":"invalid"}]', format('client_created_at %s: invalid', i));
  end loop;
  -- before the terminal's approval: taken at the approval
  perform tests.as_postgres();
  v_appr := ((select approved_at from public.pos_terminals where id = tests.tr_k(r, 't1')) at time zone v_tz)::date;
  perform private.ensure_fiscal_year(c, v_appr);
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100, null, '{"client_created_at": "2001-01-01T00:00:00Z"}'::jsonb);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next ok(tests.pos_st(o) = 'posted' and o -> 'results' -> 0 -> 'warnings' @> '[{"code":"CLOCK_SKEW"}]', 'a device clock in 2001: posted with CLOCK_SKEW');
  perform tests.as_postgres();
  return next is((select invoice_date from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), private.first_open_date(c, v_appr),
                 '... dated at the terminal''s approval (never back into an old open month)');
  -- before the shift's opening: taken at the opening
  s := tests.pos_shift(r, 't1', 0);
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100, null,
                     jsonb_build_object('shift_client_uuid', s ->> 'client_uuid', 'client_created_at', now() - interval '3 hours'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'invoice', i));
  return next ok(o -> 'results' -> 1 -> 'warnings' @> '[{"code":"CLOCK_SKEW","detail":{"field":"client_created_at"}}]', 'a sale timed before its shift opened: CLOCK_SKEW');
  -- an opening posted today blocks yesterday for that item: the sale posts today, reviewed STOCK_DATE_MOVED
  v_it := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'OP1');
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), v_it, 10, 5, null, 'opening');
  perform tests.as_postgres();
  perform private.ensure_fiscal_year(c, (now() at time zone v_tz)::date - 1);
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(v_it, 1, 100)), 100, null,
                     jsonb_build_object('shift_client_uuid', s ->> 'client_uuid', 'client_created_at', now() - interval '1 day'));
  update public.pos_shifts set opened_at = now() - interval '2 days' where id = (s ->> 'client_uuid')::uuid;
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:STOCK_DATE_MOVED', 'a sale dated before the item''s opening: posted, reviewed STOCK_DATE_MOVED');
  perform tests.as_postgres();
  return next is((select invoice_date from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), (now() at time zone v_tz)::date, '... on the opening day');
end $$;

-- ------------------------------------------------------------------ I10: R54, expired batch, stopped warehouse, the discount leg, rate limit, deleted items
create or replace function tests.test_pos_fx_13_engine_rules()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx13@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; v_it uuid; v_bt uuid; k int; e jsonb; v_since timestamptz;
begin
  -- R54: a fraction of a whole-only unit
  perform tests.as_postgres();
  update public.units set allows_fractions = false where id = tests.tr_k(r, 'piece');
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'a'), 1.5, 100)), 150);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next ok(o -> 'results' -> 0 ->> 'status' = 'rejected' and o -> 'results' -> 0 -> 'error_detail' -> 'errors' -> 0 ->> 'field' = 'qty', 'R54: 1.5 pieces rejected (qty)');
  -- an expired batch under expired_batch_policy = block
  v_it := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'EX1', true);
  v_bt := tests.stk_batch(c, v_it, 'OLD', (now() - interval '10 days')::date);
  perform tests.stk_doc(c, tests.tr_k(r, 'main'), tests.tr_k(r, 'w'), v_it, 5, 10, v_bt);
  perform tests.as_postgres();
  update public.companies set settings = settings || '{"expired_batch_policy": "block"}'::jsonb where id = c;
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(v_it, 1, 100, jsonb_build_object('batch_id', v_bt))), 100);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'EXPIRED_BATCH', 'an expired batch under block: rejected EXPIRED_BATCH');
  -- the branch's sales warehouse stopped
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = tests.tr_k(r, 'w');
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next ok(o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"warehouse_id","code":"required"}]', 'a stopped sales warehouse: rejected');
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = tests.tr_k(r, 'w');
  -- O34: the discount leg of a POS invoice
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 50}'::jsonb)), 950);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.sinv_lines((select journal_entry_id from public.sales_invoices where id = (i ->> 'client_uuid')::uuid)), 'cash:D:950 sales:C:1000 sales_discount:D:50',
                 'O34: Cr sales gross, Dr discounts allowed');
  -- delta: a deleted item
  perform tests.as_postgres();
  v_since := clock_timestamp();
  v_it := tests.stk_item(c, tests.tr_k(r, 'user'), tests.tr_k(r, 'piece'), 'DEL1');
  perform tests.as_postgres();
  delete from public.item_units where item_id = v_it;
  delete from public.items where id = v_it;
  o := tests.pos_dl(r, 'cash_u', 't1', v_since);
  return next ok(o -> 'deleted_items' @> to_jsonb(array[v_it]), 'delta lists an item deleted since');
  -- 30 uploads per terminal per minute
  for k in 1 .. 25 loop perform tests.pos_sync(r, 'cash_u', 't2', '{"docs": []}'::jsonb); end loop;
  e := tests.pos_serr(r, 'cash_u', 't2', '{"docs": []}'::jsonb);
  return next is(e, null, '... the 26th is allowed (5 used above on t1 are another key)');
  for k in 1 .. 4 loop perform tests.pos_sync(r, 'cash_u', 't2', '{"docs": []}'::jsonb); end loop;
  e := tests.pos_serr(r, 'cash_u', 't2', '{"docs": []}'::jsonb);
  return next is(e ->> 'code', 'RATE_LIMITED', 'the 31st pos_sync of a terminal within the minute: RATE_LIMITED');
end $$;
