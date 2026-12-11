-- T004 follow-ups Task 5 (N1/N2, migration 20270113000019): who may read a transfer-receipt image in the bucket payment-attachments.
-- An object is readable when a row the caller can read under its own RLS names it: document_payments (branch scope), vouchers (branch, or the
-- destination box's branch), or the draft_payments of a draft invoice. Run as `authenticated` against the harness's storage.objects shim.
-- UNTESTED here: the real storage API (signed URLs, whether its upload reads the new row back); that is e2e (sales.spec.ts).
-- Helpers: invoices.test.sql (tests.sinv_*).

-- Fixture: sinv_new + a cashier limited to the main branch (A), a branch manager limited to the main branch, a box of branch B, and the objects:
--   pa = branch A's invoice payment, pb = branch B's invoice payment, pv = a transfer voucher of branch B INTO a box of branch A,
--   pd = the image of a DRAFT invoice of branch A, po = an orphan (no row names it).
create or replace function tests.att_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.sinv_new(p_email); c uuid := tests.tr_k(r, 'company'); o uuid := tests.tr_k(r, 'user'); v_main uuid := tests.tr_k(r, 'main'); v_b uuid := tests.tr_k(r, 'b');
  v_code text; v_cu uuid; v_mu uuid; v_boxb uuid; v_o record;
  pa text := c::text || '/' || gen_random_uuid()::text || '.png'; pb text := c::text || '/' || gen_random_uuid()::text || '.png';
  pv text := c::text || '/' || gen_random_uuid()::text || '.jpg'; pd text := c::text || '/' || gen_random_uuid()::text || '.webp';
  po text := c::text || '/' || gen_random_uuid()::text || '.png';
  v_inv jsonb;
begin
  perform tests.as_postgres();
  select code into v_code from public.branches where id = v_main;
  -- the stock cashier holds no sales.invoice.* permission: this company lets cashiers save sales invoices (a role override), as the old policy needed one
  insert into public.company_role_overrides (company_id, role_code, permission, granted) values (c, 'cashier', 'sales.invoice.create', true);
  v_cu := tests.create_user('att.cashier.' || p_email); perform tests.add_member(c, v_cu, 'cashier', array[v_code]);
  v_mu := tests.create_user('att.mgr.' || p_email); perform tests.add_member(c, v_mu, 'branch_manager', array[v_code]);
  perform tests.as_user(o);
  v_boxb := (public.cash_account_upsert(c, jsonb_build_object('kind', 'cash', 'branch_id', v_b, 'name', 'خزينة فرع ب')) ->> 'id')::uuid;
  -- A's posted invoice with a bank payment that carries pa
  v_inv := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 30)), jsonb_build_array(tests.sinv_p('bank', 30, jsonb_build_object('attachment_path', pa))));
  -- A's DRAFT invoice with a bank payment that carries pd (kept in draft_payments)
  perform tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, 30)), jsonb_build_array(tests.sinv_p('bank', 30, jsonb_build_object('attachment_path', pd)))));
  perform tests.as_postgres();
  -- B's payment row and B's transfer voucher into A's box (inserted as postgres: the rows are the fixture, the policy is the subject)
  insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base, attachment_path)
  values (c, v_b, 'sales_invoice', gen_random_uuid(), 1, 'bank', tests.tr_k(r, 'bank'), 'SDG', 10, 1, 10, pb);
  insert into public.vouchers (company_id, branch_id, type, voucher_date, status, cash_account_id, to_cash_account_id, currency, amount, attachment_path)
  values (c, v_b, 'transfer', current_date, 'draft', v_boxb, tests.tr_k(r, 'box'), 'SDG', 10, pv);
  -- the shim's storage.objects: one object per path, owned by nobody
  insert into storage.objects (bucket_id, name) select 'payment-attachments', x from unnest(array[pa, pb, pv, pd, po]) x;
  return r || jsonb_build_object('cu', v_cu, 'mu', v_mu, 'pa', pa, 'pb', pb, 'pv', pv, 'pd', pd, 'po', po, 'boxb', v_boxb);
end $$;

create or replace function tests.att_can(p_user uuid, p_path text)
returns boolean language plpgsql as $$
declare v boolean;
begin
  perform tests.as_user(p_user);
  select exists (select 1 from storage.objects where bucket_id = 'payment-attachments' and name = p_path) into v;
  perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.test_att_01_06_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.att_new('att01@x.test'); c uuid := tests.tr_k(r, 'company'); cu uuid := tests.tr_k(r, 'cu'); mu uuid := tests.tr_k(r, 'mu'); o uuid := tests.tr_k(r, 'user');
  r2 jsonb := tests.att_new('att05@x.test'); v_new text := c::text || '/' || gen_random_uuid()::text || '.png'; v_n int;
begin
  -- att_01: the branch-A cashier cannot see branch B's image (before: any member holding a sales permission could)
  return next is(tests.att_can(cu, r ->> 'pb'), false, 'att_01: a branch-A cashier cannot read the image of a branch-B payment');
  -- att_02: ... but reads branch A's
  return next is(tests.att_can(cu, r ->> 'pa'), true, 'att_02: the cashier reads the image of a branch-A payment');
  return next is(tests.att_can(cu, r ->> 'pd'), true, 'att_02: ... and the image on a branch-A draft invoice');
  -- att_03: a voucher of branch B whose destination box is in A is readable by A's manager (vouchers_select), not by the cashier (no cash permission)
  return next is(tests.att_can(mu, r ->> 'pv'), true, 'att_03: the branch-A manager reads the image of a transfer voucher into a branch-A box');
  return next is(tests.att_can(cu, r ->> 'pv'), false, 'att_03: a member who cannot read vouchers does not read it');
  return next is(tests.att_can(mu, r ->> 'pb'), false, 'att_03: the branch-A manager still cannot read branch B''s invoice payment image');
  -- the owner (all branches) reads all referenced images
  return next is((tests.att_can(o, r ->> 'pa') and tests.att_can(o, r ->> 'pb') and tests.att_can(o, r ->> 'pv') and tests.att_can(o, r ->> 'pd')), true, 'att_03: the owner reads every referenced image');
  -- att_04: an orphan path is denied to everyone, the owner too
  return next is((tests.att_can(o, r ->> 'po') or tests.att_can(cu, r ->> 'po') or tests.att_can(mu, r ->> 'po')), false, 'att_04: an unreferenced object is denied to everyone');
  -- att_05: another company's folder: its owner reads their own image, this company's owner reads nothing of it
  return next is(tests.att_can(tests.tr_k(r2, 'user'), r2 ->> 'pa'), true, 'att_05: the other company''s owner reads their image');
  return next is((tests.att_can(o, r2 ->> 'pa') or tests.att_can(cu, r2 ->> 'pa')), false, 'att_05: another company''s folder is denied');
  -- a path whose first folder is not a uuid is denied (and does not raise)
  perform tests.as_postgres();
  insert into storage.buckets (id, name) values ('other-bucket', 'other-bucket') on conflict (id) do nothing;
  insert into storage.objects (bucket_id, name) values ('payment-attachments', 'not-a-uuid/x.png'), ('other-bucket', r ->> 'pa');
  return next is(tests.att_can(o, 'not-a-uuid/x.png'), false, 'att_05: a folder that is not a company uuid is denied');
  return next is((select count(*)::int from (select 1 from storage.objects where bucket_id = 'other-bucket') x), 1, 'fixture: the other-bucket row exists (as postgres)');
  perform tests.as_user(o);
  return next is((select count(*)::int from storage.objects where bucket_id = 'other-bucket'), 0, 'att_05: another bucket is not opened by this policy');
  -- att_06: the insert policy is unchanged: a member holding sales.invoice.create (the owner) and one holding sales.receipt.post still add a new object
  perform tests.as_user(o);
  return next lives_ok(format($q$insert into storage.objects (bucket_id, name) values ('payment-attachments', %L)$q$, v_new), 'att_06: an upload of a new <company>/ object is accepted');
  return next throws_ok(format($q$insert into storage.objects (bucket_id, name) values ('payment-attachments', %L)$q$, tests.tr_k(r2, 'company')::text || '/' || gen_random_uuid()::text || '.png'),
    '42501', null, 'att_06: ... and an upload into another company''s folder is still refused');
  -- the image just uploaded is not referenced yet: reading it back (a RETURNING) is what the storage API must not need
  perform tests.as_postgres();
  return next is(tests.att_can(o, v_new), false, 'att_06: a fresh upload that no row names yet is not readable (the viewer opens images of saved documents only)');
end $$;
