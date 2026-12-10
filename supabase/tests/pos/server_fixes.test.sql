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

-- ------------------------------------------------------------------ C2 / N6 (owner O41, replaces round 1 ruling A): the cashier is the uploader
-- Changed by N6: this test asserted ruling A (a named cashier other than the uploader posted under that member with the minimum of both privileges).
-- O41 forbids it: every such document is now rejected CASHIER_NOT_UPLOADER (the per-kind cases and the retry are in nav_pos/n6_cashier.test.sql).
create or replace function tests.test_pos_fx_02_cashier_and_approver()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx02@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; e jsonb; s jsonb; m jsonb;
begin
  -- a cashier's session uploads an invoice naming the manager as its cashier (the old PIN switch), 50 % off: rejected, nothing posted
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('cashier_member_id', r ->> 'mgr_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 0 ->> 'error_code'), 'rejected:CASHIER_NOT_UPLOADER',
                 'another member named as the cashier: rejected CASHIER_NOT_UPLOADER (O41)');
  return next is(o -> 'results' -> 0 -> 'error_detail',
                 jsonb_build_object('field', 'cashier_member_id', 'member_id', r ->> 'mgr_m', 'uploader_member_id', r ->> 'cash_m'),
                 '... its detail names the cashier and the uploader');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), 0, '... never posted under the named member');
  return next is((select kind || ':' || uploader_member_id::text from public.sync_issues where client_uuid = (i ->> 'client_uuid')::uuid),
                 'rejected:' || (r ->> 'cash_m'), '... a rejected issue that stores the uploader');
  -- a shift naming another cashier: rejected; a drawer movement of that (now unknown) shift stays the uploader's, reviewed SHIFT_UNKNOWN (released rule)
  s := tests.pos_shift(r, 't1', 0, jsonb_build_object('cashier_member_id', r ->> 'mgr_m'));
  m := tests.pos_move(s, 'in', 100, tests.tr_k(r, 'bank_acc'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'cash_movement', m));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 0 ->> 'error_code'), 'rejected posted:CASHIER_NOT_UPLOADER',
                 'a shift naming another cashier: rejected; its movement posts on the uploader');
  perform tests.as_postgres();
  return next is((select member_id from public.pos_cash_movements where id = (m ->> 'client_uuid')::uuid), tests.tr_k(r, 'cash_m'), '... the movement is the uploader''s');
  -- the supervisor has no bypass: the owner uploading a cashier's document is refused too
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500);
  o := tests.pos_sync(r, 'user', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 0 ->> 'error_code'), 'rejected:CASHIER_NOT_UPLOADER', 'the owner uploads a cashier''s sale: rejected (no bypass)');
  -- the honest case: the cashier's own 50 % sale posts, the discount reviewed (he has no discount right); the manager's own posts clean
  i := tests.pos_inv(r, 't1', 7, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:DISCOUNT_UNAPPROVED', 'the cashier uploads his own 50 % sale: posted, the discount reviewed');
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('cashier_member_id', r ->> 'mgr_m'));
  o := tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:', 'the manager uploads his own 50 % sale: clean');
  perform tests.as_postgres();
  return next is((select cashier_member_id::text || ':' || approved_by::text from public.sales_invoices where id = (i ->> 'client_uuid')::uuid),
                 (r ->> 'mgr_m') || ':' || (r ->> 'mgr_m'), '... under the manager, approved by him');
  return next is((select (new_data ->> 'uploader_member_id') || ':' || (new_data ->> 'approved_via') from audit.log
                   where action = 'sales_invoice_post' and record_id = (i ->> 'client_uuid')::uuid), (r ->> 'mgr_m') || ':cashier',
                 '... the audit names the uploader, approved_via cashier');
  -- price override: the cashier role holds it (fixture); without it the cashier's own price is reviewed
  perform tests.as_postgres();
  update public.company_role_overrides set granted = false where company_id = c and role_code = 'cashier' and permission = 'pos.price.override';
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 7)), 7);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_rv(i), 'PRICE_OVERRIDE_UNAPPROVED', 'a price off the list by a cashier without pos.price.override: reviewed');
  update public.company_role_overrides set granted = true where company_id = c and role_code = 'cashier' and permission = 'pos.price.override';
  -- the cashier names itself as approver without the right: unapproved, never self-approved
  i := tests.pos_inv(r, 't1', 5, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('approver_member_id', r ->> 'cash_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_rv(i), 'DISCOUNT_UNAPPROVED', 'the cashier as its own approver without the right: DISCOUNT_UNAPPROVED');
  -- m2: a device approver without pos.use at the branch (its hash could never be on this device): not taken
  perform tests.pos_pin(r, 'bm_u', '1357');
  i := tests.pos_inv(r, 't1', 6, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('approver_member_id', r ->> 'bm_m'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_rv(i), 'DISCOUNT_UNAPPROVED', 'a device approver of another branch (no pos.use here): not taken');
  -- a supervisor cannot name a member without pos.use at the branch the cashier (cross-branch storekeeper): before N6 CASHIER_NOT_ALLOWED, now he
  -- cannot name anyone else at all
  i := tests.pos_inv(r, 't1', 14, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000, null, jsonb_build_object('cashier_member_id', r ->> 'kb_m'));
  o := tests.pos_sync(r, 'user', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'CASHIER_NOT_UPLOADER', 'a member of another branch named as the cashier: CASHIER_NOT_UPLOADER');
  -- a branch-B manager cannot upload for a MAIN terminal
  e := tests.pos_serr(r, 'bm_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'a manager of another branch cannot sync this terminal');
  -- the credit customer of another branch only; an inactive customer
  perform tests.as_postgres();
  update public.customers set all_branches = false where id = tests.tr_k(r, 'cc');
  insert into public.customer_branches (company_id, customer_id, branch_id) values (c, tests.tr_k(r, 'cc'), tests.tr_k(r, 'b'));
  i := tests.pos_inv(r, 't1', 15, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000,
                     jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 1000, 'currency', 'SDG')), jsonb_build_object('customer_id', r ->> 'cc'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next ok(o -> 'results' -> 0 ->> 'status' = 'rejected' and o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"customer_id","code":"branch_not_allowed"}]',
                 'a customer of another branch: rejected (customer_id/branch_not_allowed)');
  perform tests.as_postgres();
  update public.customers set all_branches = true, is_active = false where id = tests.tr_k(r, 'cc');
  i := tests.pos_inv(r, 't1', 16, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000)), 1000,
                     jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 1000, 'currency', 'SDG')), jsonb_build_object('customer_id', r ->> 'cc'));
  o := tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i)));
  return next ok(o -> 'results' -> 0 -> 'error_detail' -> 'errors' @> '[{"field":"customer_id","code":"inactive"}]', 'an inactive customer: rejected (customer_id/inactive)');
  -- a credit sale over the limit approved on the device by the owner (sales.credit.override, POS PIN set): CREDIT_DEVICE_APPROVED review
  perform tests.as_postgres();
  update public.customers set is_active = true where id = tests.tr_k(r, 'cc');
  perform tests.pos_pin(r, 'user', '9753');
  i := tests.pos_inv(r, 't1', 17, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 150000)), 150000,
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
  o := tests.pos_pin(r, 'mgr_u', null, '2468');                                -- clearing needs the current POS PIN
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
  r jsonb := tests.pos_new('pfx05@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; i jsonb; o jsonb; v_cash uuid; m jsonb;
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
  -- m7: a drawer 'out' of 300 that reaches the closed shift: the expense is booked and the 300 is reversed into cash over/short
  m := tests.pos_move(s, 'out', 300, tests.tr_k(r, 'exp'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('cash_movement', m));
  perform tests.as_postgres();
  return next is(tests.pos_st(o) || ':' || (select error_code from public.sync_issues where client_uuid = (m ->> 'client_uuid')::uuid and kind = 'review'),
                 'posted:SHIFT_CLOSED', 'a late drawer movement: posted, reviewed SHIFT_CLOSED');
  return next is(tests.sinv_lines((o -> 'results' -> 0 ->> 'late_cash_entry_id')::uuid), 'cash:D:300 cash_over_short:C:300', '... the 300 leaves cash over/short');
  return next is((select round(sum(l.debit - l.credit), 2) from public.journal_lines l where l.company_id = c and l.account_id = v_cash), 2000.00,
                 '... the drawer stays what was counted (the 300 had left before the count): expense booked, over/short +300');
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
  r jsonb := tests.pos_new('pfx08@x.test'); c uuid := tests.tr_k(r, 'company'); v_usd uuid; v_tax uuid; v_tax2 uuid; i jsonb; o jsonb;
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
  -- round 1 (C): the reviewer's example: 1,000 + an exclusive 10 % tax declared as 9,000 on credit: no company tax explains it => TAX_UNEXPLAINED
  i := tests.pos_inv(r, 't1', 8, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, jsonb_build_object('tax_id', v_tax, 'tax_amount', 9000, 'line_total', 10000))),
                     10000, jsonb_build_array(jsonb_build_object('method', 'credit', 'amount', 10000, 'currency', 'SDG')), jsonb_build_object('customer_id', r ->> 'cc'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(o -> 'results' -> 0 ->> 'status' || ':' || (o -> 'results' -> 0 ->> 'error_code') || ':' || (o -> 'results' -> 0 -> 'error_detail' ->> 'expected_tax'),
                 'rejected:TAX_UNEXPLAINED:100.00', 'a tax of 9,000 on 1,000 at 10 %: rejected TAX_UNEXPLAINED (expected 100)');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_lines l join public.accounts a on a.id = l.account_id
                   where l.company_id = c and a.system_key = 'tax_output' and l.credit = 9000), 0, '... no 9,000 of output tax is booked');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.sync_issue_resolve(c, (o -> 'results' -> 0 ->> 'issue_id')::uuid, 'discard', null, 'ضريبة خاطئة من الجهاز') ->> 'status', 'discarded',
                 '... the resolver discards it with a reason');
  -- a tax the device names that is inactive and not the item's: unexplained
  perform tests.as_postgres();
  insert into public.taxes (company_id, name_ar, rate, is_inclusive, is_active) values (c, 'قديمة 5', 5, false, false) returning id into v_tax2;
  i := tests.pos_inv(r, 't1', 9, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, jsonb_build_object('tax_id', v_tax2, 'tax_amount', 50, 'line_total', 1050))), 1050);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(o -> 'results' -> 0 ->> 'error_code', 'TAX_UNEXPLAINED', 'an inactive tax that is not the item''s: TAX_UNEXPLAINED');
  -- m3: an SDG sale with no USD line and no dollar payment is never judged on the device rate
  i := tests.pos_inv(r, 't1', 10, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, jsonb_build_object('tax_id', v_tax, 'tax_amount', 100, 'line_total', 1100))),
                     1100, null, jsonb_build_object('rate_used', jsonb_build_object('USD', 1234)));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:', 'an SDG-only sale with an old device rate: no RATE_OUT_OF_RANGE');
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
  -- a shift issue cannot be edited (N6: a malformed shift of the uploader; naming another member is CASHIER_NOT_UPLOADER, whose discard needs a reason)
  s := tests.pos_shift(r, 't2', 0, jsonb_build_object('cashier_member_id', r ->> 'owner_m', 'note', 'x'));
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

-- ------------------------------------------------------------------ round 1 ruling B: a resolver retry judges as the ORIGINAL uploader
create or replace function tests.test_pos_fx_14_retry_as_uploader()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx14@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; v_issue uuid; v_rev uuid;
begin
  -- a cashier sells 50 % off with the manager's device PIN, an item stopped meanwhile: rejected, the issue keeps the cashier as uploader
  -- (N6: before, the manager was the named cashier; O41 makes the cashier the uploader, so the manager approves by PIN instead)
  perform tests.pos_pin(r, 'mgr_u', '2468');
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('approver_member_id', r ->> 'mgr_m'));
  v_issue := (tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_postgres();
  return next is((select uploader_member_id from public.sync_issues where id = v_issue), tests.tr_k(r, 'cash_m'), 'the rejected issue stores the uploader');
  update public.items set is_active = true where id = tests.tr_k(r, 'ci');
  -- the owner (every right) retries: still judged as the cashier who uploaded it (judged as the owner it would be CASHIER_NOT_UPLOADER), so the
  -- discount stays device-approved and reviewed
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sync_issue_resolve(c, v_issue, 'retry');
  v_rev := (o ->> 'review_issue_id')::uuid;
  return next is(o ->> 'status', 'resolved', 'the retry posts');
  perform tests.as_postgres();
  return next is((select new_data ->> 'approved_via' from audit.log where action = 'sales_invoice_post' and record_id = (i ->> 'client_uuid')::uuid), 'device_pin',
                 '... never approved_via cashier: the resolver''s rights do not lift it');
  return next is((select kind || ':' || error_code || ':' || status from public.sync_issues where id = v_rev),
                 'review:DISCOUNT_DEVICE_APPROVED:open', '... its review stays open for an explicit decision (round 2, R-3)');
  return next ok(exists (select 1 from audit.log where action = 'sync_issue_resolve' and record_id = v_issue
                           and new_data ->> 'resolver_member_id' = r ->> 'owner_m' and new_data ->> 'uploader_member_id' = r ->> 'cash_m'),
                 '... the audit says who resolved and who uploaded');
  -- m6: a CLIENT_UUID_CONFLICT issue cannot be retried
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100);
  perform tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  o := tests.pos_sync(r, 'cash_u', 't2', tests.pos_seq('invoice', i || jsonb_build_object('number', 'MAIN2-000001')));
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, (o -> 'results' -> 0 ->> 'issue_id')::uuid)) -> 'detail' -> 'errors',
                 '[{"field":"action","code":"not_retryable"}]'::jsonb, 'a CLIENT_UUID_CONFLICT issue is not retryable');
end $$;

-- ------------------------------------------------------------------ round 1 ruling D: sales and movements of a shift that arrives later join it (a reinstall)
create or replace function tests.test_pos_fx_15_reinstall_late_shift()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx15@x.test'); c uuid := tests.tr_k(r, 'company'); s1 jsonb; s2 jsonb; o jsonb; v_open uuid; v_close uuid; k int; m jsonb; b jsonb;
begin
  -- S1 is open on the server; the reinstalled device opens S2 offline, sells 3 x 4,000 cash, takes 500 out, closes counting 50,000 + 12,000 - 500
  s1 := tests.pos_shift(r, 't1', 1000);
  perform tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s1));
  s2 := tests.pos_shift(r, 't1', 50000);
  m := tests.pos_move(s2, 'out', 500, tests.tr_k(r, 'exp'));
  b := tests.pos_seq('shift', s2,
         'invoice', tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 4000)), 4000, null, jsonb_build_object('shift_client_uuid', s2 ->> 'client_uuid')),
         'invoice', tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 4000)), 4000, null, jsonb_build_object('shift_client_uuid', s2 ->> 'client_uuid')),
         'invoice', tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 4000)), 4000, null, jsonb_build_object('shift_client_uuid', s2 ->> 'client_uuid')),
         'cash_movement', m,
         'shift_close', tests.pos_close(s2, 61500));
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'rejected posted posted posted posted rejected', 'S2 open and close rejected (S1 still open); its sales and movement post');
  v_open := (o -> 'results' -> 0 ->> 'issue_id')::uuid; v_close := (o -> 'results' -> 5 ->> 'issue_id')::uuid;
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where pos_shift_client_uuid = (s2 ->> 'client_uuid')::uuid and shift_id is null), 3,
                 '... the sales keep the device shift');
  -- round 2 (R-1): the response was lost and the device sends the same batch again while S2 is still unknown: the movement is a duplicate, no false issue
  o := tests.pos_sync(r, 'cash_u', 't1', b);
  return next is(tests.pos_st(o), 'rejected duplicate duplicate duplicate duplicate rejected', 'the same batch resent: the SHIFT_UNKNOWN movement is a duplicate');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sync_issues where client_uuid = (m ->> 'client_uuid')::uuid and kind = 'rejected'), 0, '... and no rejected issue');
  -- the manager closes S1 online, then retries the S2 open and the S2 close
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.pos_shift_close(c, (s1 ->> 'client_uuid')::uuid, 1000);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.sync_issue_resolve(c, v_open, 'retry');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where shift_id = (s2 ->> 'client_uuid')::uuid), 3, 'the S2 open attaches its 3 sales');
  return next is((select count(*)::int from public.pos_cash_movements where shift_id = (s2 ->> 'client_uuid')::uuid), 1, '... and its movement');
  return next is((select string_agg(distinct status || ':' || resolution, ',') from public.sync_issues
                   where kind = 'review' and error_code = 'SHIFT_UNKNOWN' and error_detail ->> 'attached_to_shift' = s2 ->> 'client_uuid'), 'resolved:attached',
                 '... their SHIFT_UNKNOWN reviews are closed as attached (no decision needed)');
  return next is((select count(*)::int from public.sync_issues where kind = 'review' and error_code = 'SHIFT_UNKNOWN' and status = 'open' and terminal_id = tests.tr_k(r, 't1')), 0,
                 '... none left open');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.sync_issue_resolve(c, v_close, 'retry');
  perform tests.as_postgres();
  return next is((select expected_cash::text || ':' || counted_cash::text || ':' || coalesce(over_short_entry_id::text, 'none') from public.pos_shifts
                   where id = (s2 ->> 'client_uuid')::uuid), '61500.00:61500.00:none', 'the S2 close expects its sales: no fictitious overage');
end $$;

-- ------------------------------------------------------------------ round 1 ruling E: a refund counts in ONE shift; Z of an open shift; m8
create or replace function tests.test_pos_fx_16_refund_attribution()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx16@x.test'); c uuid := tests.tr_k(r, 'company'); v_a uuid; v_b uuid; i jsonb; v_inv uuid; v_l uuid; o jsonb;
begin
  -- two shifts open on the branch drawer box at once: A (cashier, MAIN1, opened 2 h ago), B (manager, MAIN2, opened 1 h ago)
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  v_a := (public.pos_shift_open(c, tests.tr_k(r, 't1'), 1000) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v_b := (public.pos_shift_open(c, tests.tr_k(r, 't2'), 5000) ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.pos_shifts set opened_at = now() - interval '2 hours' where id = v_a;
  update public.pos_shifts set opened_at = now() - interval '1 hour' where id = v_b;
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 2, 2500)), 5000, null, jsonb_build_object('shift_client_uuid', v_a));
  perform tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  v_inv := (i ->> 'client_uuid')::uuid;
  perform tests.as_postgres();
  v_l := (select id from public.sales_invoice_lines where invoice_id = v_inv);
  -- a refund of 2,500 made by the owner (cashier of neither shift): the earliest opened shift, A
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_return_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v_inv,
            'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 1)),
            'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 2500, 'currency', 'SDG'))), null);
  -- a refund of 2,500 made by the manager, B's cashier: B
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  perform public.sales_return_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v_inv,
            'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 1)),
            'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 2500, 'currency', 'SDG'))), null);
  -- m8: the X report of an open shift already expects what the close will
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.report_shift_z(c, v_a);
  return next is(trim_scale((o ->> 'refund_cash')::numeric) || ':' || trim_scale((o ->> 'expected_cash')::numeric), '2500:3500', 'Z of open A: refund 2,500, expected 1,000 + 5,000 - 2,500');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.pos_shift_close(c, v_a, 3500);
  return next is(o ->> 'refund_cash' || ':' || (o ->> 'difference'), '2500.00:0.00', 'A counts only the refund attributed to it: exact');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.pos_shift_close(c, v_b, 2500);
  return next is(o ->> 'refund_cash' || ':' || (o ->> 'difference'), '2500.00:0.00', 'B counts only the manager''s refund: exact, no fake overage');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'pos_shift'), 0, 'no over / short entry');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.report_shift_z(c, v_a);
  return next ok(o ? 'late_cash' and o ? 'net_difference' and (o ->> 'refund_cash')::numeric = 2500, 'the Z report shows refund_cash, late_cash, net_difference');
end $$;

-- ------------------------------------------------------------------ round 1 ruling F: an SDG invoice with a dollar payment is at rate 1, both engines
create or replace function tests.test_pos_fx_17_sdg_rate_one()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx17@x.test'); c uuid := tests.tr_k(r, 'company'); v_bo uuid; o jsonb; i jsonb; v_l uuid; v_tz text; d date;
  v_pay jsonb := jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 47000, 'currency', 'SDG'), jsonb_build_object('method', 'cash_usd', 'amount', 20, 'currency', 'USD'));
begin
  -- the back office: 100,000 SDG paid 47,000 SDG + $20 at 2,650 (53,000)
  v_bo := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'sv'), 1, 100000)), v_pay));
  o := tests.sinv_post(r, 'user', v_bo);
  return next is(trim_scale((o ->> 'exchange_rate')::numeric) || ':' || trim_scale((o ->> 'total_base')::numeric), '1:100000', 'back office: an SDG invoice is at rate 1, total_base = total');
  perform tests.as_postgres();
  return next is((select rate::text || ':' || amount_base::text from public.document_payments where document_id = v_bo and method = 'cash_usd'), '2650.00000000:53000.00',
                 '... the dollar rate lives on the payment row');
  -- the POS
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100000)), 100000, v_pay, jsonb_build_object('rate_used', jsonb_build_object('USD', 2650)));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  perform tests.as_postgres();
  return next is((select exchange_rate::text || ':' || total_base::text from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), '1.00000000:100000.00',
                 'POS: the same');
  -- a return of the back-office invoice copies the invoice rate: total_base right too
  v_l := (select id from public.sales_invoice_lines where invoice_id = v_bo);
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sales_return_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v_bo,
         'lines', jsonb_build_array(jsonb_build_object('original_line_id', v_l, 'qty', 1)),
         'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 100000, 'currency', 'SDG'))), null);
  return next is(trim_scale((o ->> 'exchange_rate')::numeric) || ':' || trim_scale((o ->> 'total_base')::numeric), '1:100000', 'its return: rate 1, total_base 100,000');
  -- the readers (000007) sum total_base: the day shows 200,000 sold, 100,000 returned, not hundreds of millions
  perform tests.as_postgres();
  select timezone into v_tz from public.companies where id = c;
  d := (now() at time zone v_tz)::date;
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.report_sales_summary(c, jsonb_build_object('from', d, 'to', d));
  return next is(trim_scale((o -> 'totals' ->> 'sales')::numeric) || ':' || trim_scale((o -> 'totals' ->> 'returns')::numeric), '200000:100000', 'report_sales_summary: sales 200,000, returns 100,000');
end $$;

-- ------------------------------------------------------------------ round 2 R-3: the reviewer's stopped-item example; who may close a discount review
create or replace function tests.test_pos_fx_18_retry_keeps_review()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx18@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; o jsonb; v_issue uuid; v_rev uuid; v_acc uuid;
begin
  perform tests.as_postgres();
  v_acc := tests.create_user('acc.pfx18@x.test');
  perform tests.add_member(c, v_acc, 'accountant', null);                    -- pos.sync.resolve, not sales.discount.approve
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  -- a cashier's own 50 % discount without the right, on an item stopped meanwhile: rejected
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 1000, '{"discount": 500}'::jsonb)), 500);
  v_issue := (tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_postgres();
  update public.items set is_active = true where id = tests.tr_k(r, 'ci');
  -- the accountant fixes the item by retry: the rejected issue is resolved, the discount review is OPEN
  perform tests.as_user(v_acc);
  o := public.sync_issue_resolve(c, v_issue, 'retry');
  v_rev := (o ->> 'review_issue_id')::uuid;
  perform tests.as_postgres();
  return next is((select status from public.sync_issues where id = v_issue) || ':' || (select kind || ':' || error_code || ':' || status from public.sync_issues where id = v_rev),
                 'resolved:review:DISCOUNT_UNAPPROVED:open', 'the retry resolves the rejection only: the discount review stays open');
  perform tests.as_user(v_acc);
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'accept', null, 'ok')$q$, c, v_rev)) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'accepting a discount review needs sales.discount.approve: the accountant cannot');
  -- a review of a POSTED sale is never discarded (it would look like a sale that did not happen): refused for everyone, also the manager
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'discard', null, 'x')$q$, c, v_rev)) -> 'detail' -> 'errors',
                 '[{"field":"action","code":"not_discardable"}]'::jsonb, 'discard of a review: action/not_discardable');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'accept')$q$, c, v_issue)) -> 'detail' -> 'errors',
                 '[{"field":"action","code":"not_applicable"},{"field":"issue_id","code":"not_open"}]'::jsonb, 'accept of a rejected issue: action/not_applicable');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.sync_issue_resolve(c, v_rev, 'accept', null, 'الخصم مقبول');
  return next is(o ->> 'status' || ':' || (o ->> 'resolution'), 'resolved:reviewed', 'the branch manager accepts it: resolved / reviewed');
  perform tests.as_postgres();
  return next is((select status || ':' || resolution || ':' || resolved_by_member_id::text || ':' || resolution_note from public.sync_issues where id = v_rev),
                 'resolved:reviewed:' || (r ->> 'mgr_m') || ':الخصم مقبول', '... stored with who, and the note');
  return next ok(exists (select 1 from audit.log where action = 'sync_issue_resolve' and record_id = v_rev and new_data ->> 'action' = 'accept'), '... audited');
  -- the device sees the accepted review as resolved / reviewed, never discarded
  o := tests.pos_dl(r, 'cash_u', 't1', now() - interval '1 hour');
  return next is((select x ->> 'kind' || ':' || (x ->> 'status') || ':' || (x ->> 'resolution') from jsonb_array_elements(o -> 'issues') x where x ->> 'issue_id' = v_rev::text),
                 'review:resolved:reviewed', 'pos_delta publishes it as review / resolved / reviewed');
end $$;

-- ------------------------------------------------------------------ round 2 R-2: a refund a closed shift claimed is never taken by a shift uploaded late
create or replace function tests.test_pos_fx_19_refund_claimed_once()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx19@x.test'); c uuid := tests.tr_k(r, 'company'); v_a uuid; sb jsonb; i jsonb; v_inv uuid; o jsonb;
begin
  -- A (MAIN1, online) opened 2 h ago; a sale of 5,000 cash in A; the owner refunds 2,500 cash from the branch box; A closes exact and claims it
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  v_a := (public.pos_shift_open(c, tests.tr_k(r, 't1'), 1000) ->> 'id')::uuid;
  perform tests.as_postgres();
  update public.pos_shifts set opened_at = now() - interval '2 hours' where id = v_a;
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 2, 2500)), 5000, null, jsonb_build_object('shift_client_uuid', v_a));
  perform tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  v_inv := (i ->> 'client_uuid')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sales_return_post(c, jsonb_build_object('request_id', gen_random_uuid(), 'invoice_id', v_inv,
            'lines', jsonb_build_array(jsonb_build_object('original_line_id', (select id from public.sales_invoice_lines where invoice_id = v_inv), 'qty', 1)),
            'payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 2500, 'currency', 'SDG'))), null);
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  o := public.pos_shift_close(c, v_a, 3500);
  return next is(o ->> 'refund_cash' || ':' || (o ->> 'difference'), '2500.00:0.00', 'A closes exact and claims the refund');
  -- B (MAIN2, offline) opened 3 h ago, i.e. EARLIER than A, closed now, uploaded after A's close: it never paid the refund
  sb := tests.pos_shift(r, 't2', 4000) || jsonb_build_object('opened_at', now() - interval '3 hours');
  o := tests.pos_sync(r, 'cash_u', 't2', tests.pos_seq('shift', sb, 'shift_close', jsonb_build_object('shift_client_uuid', sb ->> 'client_uuid', 'closed_at', now(), 'counted_cash', 4000)));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 1 ->> 'refund_cash') || ':' || (o -> 'results' -> 1 ->> 'difference'), 'posted posted:0:0.00',
                 'B, uploaded late with an earlier opening, takes no refund: no fake overage');
  perform tests.as_postgres();
  return next is((select count(*)::int || ':' || min(shift_id::text) from public.pos_shift_refund_claims where company_id = c), '1:' || v_a::text,
                 'the refund is claimed once, by A');
  return next is((select count(*)::int from public.journal_entries where company_id = c and source_type = 'pos_shift'), 0, 'no over / short entry at all');
end $$;

-- ------------------------------------------------------------------ device review I-3: changing a POS PIN needs the current one; the admin clears a forgotten one
create or replace function tests.test_pos_fx_20_pos_pin_change()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pfx20@x.test'); c uuid := tests.tr_k(r, 'company'); r2 jsonb; o jsonb; v_h text; k int; e jsonb;
begin
  o := tests.pos_pin(r, 'cash_u', '1357');
  return next is(o ->> 'ok', 'true', 'a first POS PIN needs only the session');
  perform tests.as_postgres();
  v_h := (select pos_pin_hash from public.company_members where id = tests.tr_k(r, 'cash_m'));
  -- changing it: without, with a wrong, with the right current PIN
  return next is(tests.pos_pin(r, 'cash_u', '2468'), '{"ok": false, "code": "INVALID_PIN"}'::jsonb, 'a change without the current PIN: INVALID_PIN');
  return next is(tests.pos_pin(r, 'cash_u', '2468', '0000'), '{"ok": false, "code": "INVALID_PIN"}'::jsonb, '... with a wrong current PIN: INVALID_PIN');
  return next is(tests.pos_pin(r, 'cash_u', null, '9999'), '{"ok": false, "code": "INVALID_PIN"}'::jsonb, '... nor can it be cleared without it');
  perform tests.as_postgres();
  return next is((select pos_pin_hash || ':' || pos_pin_failed_count from public.company_members where id = tests.tr_k(r, 'cash_m')), v_h || ':3',
                 '... the PIN is unchanged and the three wrong attempts are counted');
  return next ok((select count(*) = 3 and bool_and(new_data = '{"locked": false}'::jsonb) from audit.log where action = 'pos_pin_change_refused' and record_id = tests.tr_k(r, 'cash_m')),
                 '... each refusal audited without any value');
  return next is(tests.pos_pin(r, 'cash_u', '2468', '1357') ->> 'ok', 'true', 'with the right current PIN: changed');
  perform tests.as_postgres();
  return next ok((select pos_pin_hash <> v_h and pos_pin_failed_count = 0 from public.company_members where id = tests.tr_k(r, 'cash_m')), '... new hash, counter reset');
  -- lockout: the 5th wrong current PIN locks the change for 5 minutes; then even the right one is refused
  for k in 1 .. 4 loop perform tests.pos_pin(r, 'cash_u', '1111', '0000'); end loop;
  o := tests.pos_pin(r, 'cash_u', '1111', '0000');
  return next ok(o ->> 'code' = 'INVALID_PIN' and (o ->> 'locked_until')::timestamptz > now() + interval '4 minutes 50 seconds', 'the 5th wrong current PIN locks for 5 minutes');
  o := tests.pos_pin(r, 'cash_u', '1111', '2468');
  return next ok(o ->> 'code' = 'INVALID_PIN' and o ? 'locked_until', '... while locked the right current PIN is refused too');
  perform tests.as_postgres();
  update public.company_members set pos_pin_locked_until = now() - interval '1 second' where id = tests.tr_k(r, 'cash_m');
  return next is(tests.pos_pin(r, 'cash_u', '1111', '2468') ->> 'ok', 'true', '... after the lock, the right current PIN works');
  -- forgotten PIN: the owner (members.manage) clears it; the member sets a new one with the session only
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  e := tests.inv_err(format($q$select public.member_clear_pos_pin(%L, %L)$q$, c, tests.tr_k(r, 'cash_m')));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a branch manager (no members.manage) cannot clear another member''s POS PIN');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.member_clear_pos_pin(c, tests.tr_k(r, 'cash_m'));
  return next is(o ->> 'ok' || ':' || (o ->> 'had_pos_pin'), 'true:true', 'the owner clears it');
  perform tests.as_postgres();
  return next ok((select pos_pin_hash is null from public.company_members where id = tests.tr_k(r, 'cash_m'))
                 and exists (select 1 from audit.log where action = 'pos_pin_cleared_by_admin' and record_id = tests.tr_k(r, 'cash_m')
                               and new_data ->> 'by_member_id' = r ->> 'owner_m'), '... audited with who cleared it');
  return next is(tests.pos_pin(r, 'cash_u', '8642') ->> 'ok', 'true', '... the member sets a new one with the session only');
  -- cross-company: the owner of another company can neither clear it through that company nor through this one
  perform tests.as_postgres();
  r2 := tests.pos_new('pfx20b@x.test');
  perform tests.as_user(tests.tr_k(r2, 'user'));
  e := tests.inv_err(format($q$select public.member_clear_pos_pin(%L, %L)$q$, tests.tr_k(r2, 'company'), tests.tr_k(r, 'cash_m')));
  return next is(e ->> 'code', 'NOT_FOUND', 'another company''s owner, through his company: NOT_FOUND');
  perform tests.as_user(tests.tr_k(r2, 'user'));
  e := tests.inv_err(format($q$select public.member_clear_pos_pin(%L, %L)$q$, c, tests.tr_k(r, 'cash_m')));
  return next is(e ->> 'code', 'NOT_A_MEMBER', '... through this company: NOT_A_MEMBER');
  perform tests.as_postgres();
  return next ok((select pos_pin_hash is not null from public.company_members where id = tests.tr_k(r, 'cash_m')), '... the PIN is intact');
end $$;
