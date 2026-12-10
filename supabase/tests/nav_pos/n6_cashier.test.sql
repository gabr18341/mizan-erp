-- (Its own test group: the pos bundle is close to the 1.9 MB limit of scripts/db-test-bundle.mjs.)
-- N6 item 1 (migration 20270113000012, owner O41): the cashier of every device document is the member whose session uploads it. A document naming
-- another cashier, or belonging to another cashier's known shift, is rejected CASHIER_NOT_UPLOADER (never posted under the named member); a resolver
-- cannot retry it (it is judged as the same uploader and its cashier is not editable) and discards it with a reason; a late shift adopts only its own
-- cashier's documents; an online close is the shift cashier's (or a supervisor's with pos.sync.resolve). Reviews of the honest documents are unchanged.
-- Helpers: pos/sync.test.sql (tests.pos_*), pos/shifts.test.sql (tests.pos_shift), pos/server_fixes.test.sql (tests.pos_close, pos_move, pos_rv),
-- sales/invoices.test.sql (tests.sinv_*), inventory/transfers.test.sql (tests.tr_*), inventory/catalog.test.sql (tests.inv_err).

-- the result of one document: status:error_code:detail.field
create or replace function tests.n6p_r(o jsonb, p_i int default 0)
returns text language sql immutable as $$
  select (o -> 'results' -> p_i ->> 'status') || ':' || coalesce(o -> 'results' -> p_i ->> 'error_code', '') || ':'
         || coalesce(o -> 'results' -> p_i -> 'error_detail' ->> 'field', '') $$;

-- ------------------------------------------------------------------ n6_01 the honest case posts; every kind naming another member is rejected
create or replace function tests.test_n6_01_cashier_is_uploader()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n601@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; s2 jsonb; i jsonb; m jsonb; o jsonb; v_mgr uuid := tests.tr_k(r, 'mgr_m');
  v_before int;
begin
  -- honest: the cashier's own shift, sale, drawer movement and close, all uploaded by his session
  s := tests.pos_shift(r, 't1', 1000);
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 2000)), 2000, null, jsonb_build_object('shift_client_uuid', s ->> 'client_uuid'));
  m := tests.pos_move(s, 'out', 300, tests.tr_k(r, 'exp'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s, 'invoice', i, 'cash_movement', m));
  return next is(tests.pos_st(o), 'posted posted posted', 'the cashier''s own shift, sale and movement post');
  perform tests.as_postgres();
  v_before := (select count(*)::int from public.journal_entries where company_id = c);
  -- another member's session sends documents of the cashier's open shift: each refused, nothing posted
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 500)), 500, null,
                     jsonb_build_object('shift_client_uuid', s ->> 'client_uuid', 'cashier_member_id', v_mgr));
  o := tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:shift_client_uuid', 'invoice: his own name on another cashier''s shift: rejected');
  return next is(o -> 'results' -> 0 -> 'error_detail' ->> 'member_id', r ->> 'cash_m', '... the detail names the shift''s cashier');
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 500)), 500, null, jsonb_build_object('shift_client_uuid', s ->> 'client_uuid'));
  o := tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:cashier_member_id', 'invoice: the cashier''s name uploaded by another member: rejected');
  o := tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('cash_movement', tests.pos_move(s, 'out', 50000, tests.tr_k(r, 'exp'))));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:shift_client_uuid', 'drawer movement into another cashier''s shift: rejected');
  o := tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('shift_close', tests.pos_close(s, 0)));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:shift_client_uuid', 'close of another cashier''s shift: rejected (no shortage in his name)');
  s2 := tests.pos_shift(r, 't2', 0);
  o := tests.pos_sync(r, 'mgr_u', 't2', tests.pos_seq('shift', s2));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:cashier_member_id', 'shift naming another member: rejected');
  -- the owner (every right) has no bypass either
  o := tests.pos_sync(r, 'user', 't2', tests.pos_seq('shift', tests.pos_shift(r, 't2', 0)));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:cashier_member_id', 'the owner uploading a cashier''s shift: rejected');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.journal_entries where company_id = c), v_before, 'no entry was posted by the refused documents');
  return next is((select status || ':' || coalesce(closed_at::text, '-') from public.pos_shifts where id = (s ->> 'client_uuid')::uuid), 'open:-',
                 'the cashier''s shift is still open');
  return next is((select count(*)::int from public.pos_shifts where id = (s2 ->> 'client_uuid')::uuid), 0, 'no shift under the named member');
  return next is((select count(*)::int from public.sync_issues where company_id = c and kind = 'rejected' and error_code = 'CASHIER_NOT_UPLOADER'
                     and uploader_member_id = v_mgr), 5, 'five rejected issues, each storing the uploading member');
  -- the cashier closes his own shift: expected 1000 + 2000 - 300
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift_close', tests.pos_close(s, 2700)));
  return next is(tests.pos_st(o) || ':' || trim_scale((o -> 'results' -> 0 ->> 'difference')::numeric), 'posted:0',
                 'the cashier closes his own shift exactly: the colleague''s refused close of it does not block his own (F)');
  perform tests.as_postgres();
  return next is((select status || ':' || resolution || ':' || resolved_by_member_id::text from public.sync_issues
                   where client_uuid = (s ->> 'client_uuid')::uuid and doc_type = 'shift_close'), 'resolved:superseded:' || (r ->> 'cash_m'),
                 '... the colleague''s rejected close is superseded in the same transaction (no resolver acts on it)');
  return next ok(exists (select 1 from audit.log where company_id = c and action = 'sync_issue_superseded'
                           and new_data ->> 'client_uuid' = s ->> 'client_uuid' and (new_data ->> 'online')::boolean = false), '... audited');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift_close', tests.pos_close(s, 2700)));
  return next is(tests.pos_st(o), 'duplicate', '... and his close sent again is a duplicate');
  -- existing reviews unchanged: a supervisor's offline approval (approver <> cashier) is always a review
  perform tests.pos_pin(r, 'mgr_u', '2468');
  i := tests.pos_inv(r, 't1', 4, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, '{"discount": 500}'::jsonb)), 500, null,
                     jsonb_build_object('approver_member_id', v_mgr));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:DISCOUNT_DEVICE_APPROVED', 'a supervisor''s device approval: posted and reviewed as before');
  -- a SHIFT_UNKNOWN sale of the cashier himself is not refused (the shift is not known: nothing to compare)
  i := tests.pos_inv(r, 't1', 5, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 100)), 100, null, jsonb_build_object('shift_client_uuid', gen_random_uuid()));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o) || ':' || tests.pos_rv(i), 'posted:SHIFT_UNKNOWN', 'his sale into an unknown shift: posted with the released review');
end $$;

-- ------------------------------------------------------------------ n6_02 a resolver cannot launder it; discard needs a reason; CASHIER_NOT_ALLOWED stays
create or replace function tests.test_n6_02_retry_and_discard()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n602@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; s jsonb; o jsonb; v_iss uuid; v_iss2 uuid; v_iss3 uuid;
begin
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 900)), 900, null, jsonb_build_object('cashier_member_id', r ->> 'mgr_m'));
  v_iss := (tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, v_iss)) -> 'detail' -> 'errors',
                 '[{"field":"action","code":"not_retryable"}]'::jsonb, 'the owner cannot retry a CASHIER_NOT_UPLOADER document');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next ok(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry', %L::jsonb)$q$, c, v_iss,
                   i || jsonb_build_object('cashier_member_id', r ->> 'cash_m'))) -> 'detail' -> 'errors' @> '[{"field":"payload","code":"edit_not_allowed"}]',
                 '... nor rename its cashier in a corrected payload');
  -- a document rejected for another reason that still names another member (e.g. queued before N6): its retry is judged as its uploader and refused
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  i := tests.pos_inv(r, 't1', 2, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 400)), 400);
  v_iss2 := (tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_postgres();
  update public.items set is_active = true where id = tests.tr_k(r, 'ci');
  update public.sync_issues set payload = payload || jsonb_build_object('cashier_member_id', r ->> 'mgr_m') where id = v_iss2;   -- the old shape
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, v_iss2)) ->> 'code', 'CASHIER_NOT_UPLOADER',
                 'retrying an older issue whose document names another member: CASHIER_NOT_UPLOADER');
  perform tests.as_postgres();
  return next is((select status || ':' || error_code from public.sync_issues where id = v_iss2) || ':'
                 || (select count(*) from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), 'open:VALIDATION_FAILED:0',
                 '... the issue stays open and nothing posts');
  -- discard: a reason is required for every kind of CASHIER_NOT_UPLOADER document
  s := tests.pos_shift(r, 't2', 0, jsonb_build_object('cashier_member_id', r ->> 'mgr_m'));
  v_iss3 := (tests.pos_sync(r, 'cash_u', 't2', tests.pos_seq('shift', s)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'discard')$q$, c, v_iss3)) -> 'detail' -> 'errors',
                 '[{"field":"reason","code":"required"}]'::jsonb, 'discarding a CASHIER_NOT_UPLOADER shift needs a reason');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sync_issue_resolve(c, v_iss3, 'discard', null, 'وردية باسم زميل');
  return next is(o ->> 'status', 'discarded', '... with one it is discarded');
  perform tests.as_user(tests.tr_k(r, 'user'));
  o := public.sync_issue_resolve(c, v_iss, 'discard', null, 'البيع يُدخل من المكتب كبيع عادي');
  perform tests.as_postgres();
  return next is((select status || ':' || resolution_note from public.sync_issues where id = v_iss), 'discarded:البيع يُدخل من المكتب كبيع عادي',
                 'the rejected invoice is discarded with the reason kept');
  return next is((select count(*)::int from public.sales_invoices where id in (select client_uuid from public.sync_issues where id in (v_iss, v_iss3))), 0,
                 'nothing was ever posted for them');
  -- CASHIER_NOT_ALLOWED stays for an uploader who lost pos.use before the retry
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  i := tests.pos_inv(r, 't1', 3, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 400)), 400);
  v_iss := (tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_postgres();
  update public.items set is_active = true where id = tests.tr_k(r, 'ci');
  update public.company_members set status = 'suspended' where id = tests.tr_k(r, 'cash_m');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.sync_issue_resolve(%L, %L, 'retry')$q$, c, v_iss)) ->> 'code', 'CASHIER_NOT_ALLOWED',
                 'the uploader suspended before the retry: CASHIER_NOT_ALLOWED as before');
end $$;

-- ------------------------------------------------------------------ n6_03 a late shift adopts only its own cashier's documents
create or replace function tests.test_n6_03_late_shift_own_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n603@x.test'); c uuid := tests.tr_k(r, 'company'); s jsonb; i jsonb; m jsonb; m2 jsonb; o jsonb;
begin
  s := tests.pos_shift(r, 't1', 0);                                              -- the cashier's shift, not uploaded yet
  m := tests.pos_move(s, 'out', 5000, tests.tr_k(r, 'exp'));                     -- another member books an expense on it first
  o := tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('cash_movement', m));
  return next is(tests.pos_st(o), 'posted', 'a movement of an unknown shift posts on its uploader (released rule)');
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 700)), 700, null, jsonb_build_object('shift_client_uuid', s ->> 'client_uuid'));
  m2 := tests.pos_move(s, 'in', 200, tests.tr_k(r, 'bank_acc'));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i, 'cash_movement', m2));
  return next is(tests.pos_st(o), 'posted posted', 'the cashier''s own sale and movement post before his shift (SHIFT_UNKNOWN)');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s));
  return next is(tests.pos_st(o) || ':' || (o -> 'results' -> 0 ->> 'attached_invoices') || ':' || (o -> 'results' -> 0 ->> 'attached_movements'), 'posted:1:1',
                 'his shift arrives: it adopts his sale and his movement only');
  perform tests.as_postgres();
  return next is((select coalesce(shift_id::text, '-') || ':' || member_id::text from public.pos_cash_movements where id = (m ->> 'client_uuid')::uuid),
                 '-:' || (r ->> 'mgr_m'), 'the other member''s movement stays out of his drawer, on its uploader');
  return next is((select status from public.sync_issues where client_uuid = (m ->> 'client_uuid')::uuid and kind = 'review'), 'open',
                 '... with its SHIFT_UNKNOWN review open for a resolver');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift_close', tests.pos_close(s, 900)));
  return next is(trim_scale((o -> 'results' -> 0 ->> 'expected_cash')::numeric) || ':' || trim_scale((o -> 'results' -> 0 ->> 'difference')::numeric), '900:0',
                 'his close expects 700 + 200, not the colleague''s 5,000 out');
end $$;

-- ------------------------------------------------------------------ n6_04 the online close: the shift's cashier or a supervisor
create or replace function tests.test_n6_04_online_close()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n604@x.test'); c uuid := tests.tr_k(r, 'company'); v_c2 uuid; o jsonb; e jsonb; v_sid uuid;
begin
  perform tests.as_postgres();
  v_c2 := tests.create_user('c2.n604@x.test');
  perform tests.add_member(c, v_c2, 'cashier');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  v_sid := (public.pos_shift_open(c, tests.tr_k(r, 't1'), 100) ->> 'id')::uuid;
  perform tests.as_user(v_c2);
  e := tests.inv_err(format('select public.pos_shift_close(%L, %L, 0)', c, v_sid));
  return next is(e ->> 'code' || ':' || (e -> 'detail' ->> 'field'), 'CASHIER_NOT_UPLOADER:shift_id', 'a colleague cannot close the cashier''s shift online');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  o := public.pos_shift_close(c, v_sid, 90);
  return next is(o ->> 'status' || ':' || trim_scale((o ->> 'difference')::numeric), 'closed:-10', 'a supervisor (pos.sync.resolve) closes a shift its cashier left open');
  perform tests.as_postgres();
  return next is((select closed_by_member_id from public.pos_shifts where id = v_sid), tests.tr_k(r, 'mgr_m'), '... recorded as the closer');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  v_sid := (public.pos_shift_open(c, tests.tr_k(r, 't1'), 0) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(public.pos_shift_close(c, v_sid, 0) ->> 'status', 'closed', 'the cashier closes his own shift online');
end $$;

-- ------------------------------------------------------------------ n6_09 rule F (fix round 1): close only, open only; a discard is final
create or replace function tests.test_n6_09_discard_is_final()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('n609@x.test'); c uuid := tests.tr_k(r, 'company'); i jsonb; s jsonb; s2 jsonb; o jsonb; v_iss uuid; v_sid uuid;
begin
  -- an invoice of A uploaded by B: rejected; the manager discards it and re-enters the sale in the back office; A's own upload later: discarded, no posting
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 800)), 800);
  v_iss := (tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('invoice', i)) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sync_issue_resolve(c, v_iss, 'discard', null, 'أُدخل البيع من المكتب');
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o), 'discarded', 'the cashier''s own upload of a discarded invoice answers discarded');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), 0, '... it is never booked a second time');
  -- a shift of A uploaded by B, still open: A's own upload of it is still answered by that issue (rule F is for a close only)
  s := tests.pos_shift(r, 't1', 0);
  perform tests.pos_sync(r, 'mgr_u', 't1', tests.pos_seq('shift', s));
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('shift', s));
  return next is(tests.n6p_r(o), 'rejected:CASHIER_NOT_UPLOADER:', 'a shift: the open rejected issue still answers (no override outside a close)');
  -- a close of A's shift by B, discarded: A's own device close answers discarded (final); A closes online instead
  s2 := tests.pos_shift(r, 't2', 100);
  perform tests.pos_sync(r, 'cash_u', 't2', tests.pos_seq('shift', s2));
  v_iss := (tests.pos_sync(r, 'mgr_u', 't2', tests.pos_seq('shift_close', tests.pos_close(s2, 0))) -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.sync_issue_resolve(c, v_iss, 'discard', null, 'إقفال باسم زميل');
  o := tests.pos_sync(r, 'cash_u', 't2', tests.pos_seq('shift_close', tests.pos_close(s2, 100)));
  return next is(tests.pos_st(o), 'discarded', 'a DISCARDED colleague close stays final for the device close too');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(public.pos_shift_close(c, (s2 ->> 'client_uuid')::uuid, 100) ->> 'status', 'closed', '... the cashier closes it online');
  -- an OPEN colleague close is superseded by the online close as well
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  v_sid := (public.pos_shift_open(c, tests.tr_k(r, 't2'), 0) ->> 'id')::uuid;
  v_iss := (tests.pos_sync(r, 'mgr_u', 't2', tests.pos_seq('shift_close', jsonb_build_object('shift_client_uuid', v_sid, 'closed_at', now(), 'counted_cash', 0)))
            -> 'results' -> 0 ->> 'issue_id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  perform public.pos_shift_close(c, v_sid, 0);
  perform tests.as_postgres();
  return next is((select status || ':' || resolution from public.sync_issues where id = v_iss), 'resolved:superseded', 'an online close supersedes the colleague''s open close');
end $$;
