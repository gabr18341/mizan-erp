-- M2 (migration 20270121000002): the due date of a purchase invoice (purchase_invoices.due_date).
--   pdue_01 the column, its check (due_date >= invoice_date), who reads it (the invoice's own RLS), no write grant
--   pdue_02 the backfill block of the migration (a copy; scripts/__tests__/pur-due-date-backfill-drift.test.mjs keeps it identical): a posted
--           or cancelled-after-post invoice gets invoice_date + the supplier's terms; a supplier without terms keeps null (as before M2); a draft
--           keeps null; a second run changes nothing
--   pdue_03 the default: not sent = automatic (stored null on the draft), resolved at post to the posted date + the supplier's terms; a supplier
--           without terms: null (the sales rule), a date chosen for his invoice is stored
--   pdue_04 an explicit due date is stored on the draft and kept by the post
--   pdue_05 validation: invalid | before_invoice_date | too_far at save (against the invoice date, or today when the draft has none); at post
--   pdue_06 "not sent stays unchanged", null = back to automatic, an automatic date follows a changed date and supplier; the request hash
--   pdue_07 immutable after posting: save_draft refuses the posted invoice, the replay returns the same date, the cancel keeps it
--   pdue_08 the AP aging reads the stored date: changing the supplier's terms afterwards does NOT move an existing invoice's due date; an
--           invoice without one (no terms) is due as before M2 (on its date; on its date + terms the supplier is given later)
--   pdue_09 review finding 1: a supplier without terms keeps today's oldest-debt-first order (opening, then invoices by date): the open items,
--           the aging, the opening undo and the automatic payment give exactly the numbers they gave before M2
-- Helpers: purchases_invoices/invoices.test.sql (tests.pin_*), purchases_payments/payments.test.sql (tests.ppay_new: po_new + s1 with 30 days
-- terms, today; tests.ppay_sup), inventory/catalog.test.sql (tests.inv_err), inventory/stock_vouchers_dates.test.sql (tests.dd_cover),
-- accounting/accounts.test.sql (tests.acc_new_company).

-- the migration's backfill statement (a copy; scripts/__tests__/pur-due-date-backfill-drift.test.mjs keeps the copy identical); returns the rows it updated
create or replace function tests.pdue_run_backfill()
returns int language plpgsql as $$
declare v_n int;
begin
-- ==== BEGIN BACKFILL M2-DUE ====
update public.purchase_invoices i
   set due_date = i.invoice_date + s.payment_terms_days
  from public.suppliers s
 where s.company_id = i.company_id and s.id = i.supplier_id
   and i.number is not null and i.due_date is null and s.payment_terms_days is not null;
-- ==== END BACKFILL M2-DUE ====
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- the save errors ([{field, code, ...}]) of a payload as a user
create or replace function tests.pdue_verrs(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$ begin return tests.pin_serr(r, p_user, p_payload) -> 'detail' -> 'errors'; end $$;

-- the stored due date of an invoice (read as postgres)
create or replace function tests.pdue_due(p_id uuid)
returns date language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select i.due_date from public.purchase_invoices i where i.id = p_id);
end $$;

-- the aging items of one supplier as text: due_date:days_past_due:owed (oldest first), and the row's buckets
create or replace function tests.pdue_aging(r jsonb, p_sup uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return public.report_ap_aging(tests.tr_k(r, 'company'), jsonb_build_object('supplier_id', p_sup)) -> 'rows' -> 0;
end $$;

-- ------------------------------------------------------------------ pdue_01 the column, the check, who reads it
create or replace function tests.test_pdue_01_column()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue01@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date;
  o jsonb := tests.acc_new_company('pdue01o@x.test'); v_id uuid; v_b uuid; e jsonb;
begin
  return next has_column('public', 'purchase_invoices', 'due_date', 'purchase_invoices.due_date exists');
  return next col_type_is('public', 'purchase_invoices', 'due_date', 'date', '... a date');
  return next col_is_null('public', 'purchase_invoices', 'due_date', '... nullable (a draft without one follows its date and supplier)');
  return next col_hasnt_default('public', 'purchase_invoices', 'due_date', '... without a default');
  v_id := ((tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10))))) ->> 'id')::uuid;
  v_b := tests.pin_draft(r, 'user', jsonb_build_object('warehouse_id', r ->> 'wb', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.pin_l(a, 1, 5)),
           'due_date', td + 3));
  -- the check: never before the invoice date (a draft without a date passes: its date is the day of the post)
  perform tests.as_postgres();
  return next throws_ok(format($q$update public.purchase_invoices set due_date = invoice_date - 1 where id = %L$q$, v_id), '23514', null,
                        'a due date before the invoice date breaks purchase_invoices_due_date_check');
  return next lives_ok(format($q$update public.purchase_invoices set due_date = invoice_date where id = %L$q$, v_id), 'the invoice date itself is allowed');
  update public.purchase_invoices set due_date = invoice_date + 30 where id = v_id;
  -- readers: the invoice's own rule (owner yes; another company and the manager of branch B not for a MAIN invoice; B's draft yes)
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is((select due_date from public.purchase_invoices where id = v_id), td + 30, 'the owner reads the due date');
  perform tests.as_user((o ->> 'user')::uuid);
  return next is((select count(*)::int from public.purchase_invoices where id in (v_id, v_b)), 0, 'the owner of another company reads none');
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  return next is((select string_agg(coalesce(due_date::text, '-'), ',') from public.purchase_invoices where id in (v_id, v_b)), (td + 3)::text,
                 'the manager of B reads the due date of B''s draft only');
  -- no write grant: a member cannot change it directly
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format($q$update public.purchase_invoices set due_date = due_date + 1 where id = %L$q$, v_id), '42501', null,
                        'no member writes purchase_invoices directly (the due date included)');
end $$;

-- ------------------------------------------------------------------ pdue_02 the backfill block
create or replace function tests.test_pdue_02_backfill()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue02@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date;
  s1 uuid := tests.tr_k(r, 's1'); s0 uuid := tests.ppay_sup(r, 'مورد بلا مدة'); v_p uuid; v_0 uuid; v_x uuid; v_d uuid; v_cd uuid; v_n int;
begin
  v_p := (tests.ppay_inv(r, s1, 1, 10) ->> 'id')::uuid;
  v_0 := (tests.ppay_inv(r, s0, 1, 10) ->> 'id')::uuid;
  v_x := (tests.ppay_inv(r, s1, 1, 10) ->> 'id')::uuid;
  perform tests.pin_cancel(r, 'user', v_x);
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('invoice_date', td)));
  v_cd := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('invoice_date', td)));
  perform tests.pin_cancel(r, 'user', v_cd);
  -- the data as it was before the migration: no due date anywhere
  perform tests.as_postgres();
  update public.purchase_invoices set due_date = null where company_id = c;
  v_n := tests.pdue_run_backfill();
  return next ok(v_n >= 2, 'the backfill updates the invoices that were posted, of suppliers with terms (' || v_n || ' rows in the whole database)');
  return next is(tests.pdue_due(v_p), td + 30, 'a posted invoice: its date + the supplier''s 30 days');
  return next is(tests.pdue_due(v_0), null::date, 'a supplier without terms: keeps null, the value it had (the aging counts it due on its date)');
  return next is(tests.pdue_due(v_x), td + 30, 'a cancelled invoice that was posted gets it too (never read, kept consistent)');
  return next is(tests.pdue_due(v_d), null::date, 'a draft keeps null: it follows its date and supplier until it is posted');
  return next is(tests.pdue_due(v_cd), null::date, 'a cancelled draft (never posted) keeps null');
  return next is(tests.pdue_run_backfill(), 0, 'a second run updates no row');
  -- the backfilled date is a stored date: the post of the draft later resolves its own
  perform tests.pin_post(r, 'user', v_d);
  return next is(tests.pdue_due(v_d), td + 30, 'the draft gets its date at post');
end $$;

-- ------------------------------------------------------------------ pdue_03 the default: automatic until the post
create or replace function tests.test_pdue_03_default()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci');
  td date := (r ->> 'today')::date; v_p date := td - 40; s0 uuid := tests.ppay_sup(r, 'مورد بلا مدة'); s jsonb; o jsonb; v_d uuid;
begin
  perform tests.dd_cover(c, v_p - 5);
  -- no date, no due date sent: stored null (automatic); the result says what it is now
  s := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10))));
  return next is((s -> 'due_date', s ->> 'effective_due_date'), ('null'::jsonb, (td + 30)::text),
                 'a new draft without a due date: due_date null (automatic), effective_due_date = today + the supplier''s 30 days');
  return next is(tests.pdue_due((s ->> 'id')::uuid), null::date, '... stored null');
  o := tests.pin_post(r, 'user', (s ->> 'id')::uuid);
  return next is(o ->> 'due_date', (td + 30)::text, 'posted: the posted date (today) + 30 days');
  return next is(tests.pdue_due((s ->> 'id')::uuid), td + 30, '... stored');
  -- a past invoice date: its own date + the terms (overdue already)
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 10)), jsonb_build_object('invoice_date', v_p)));
  o := tests.pin_post(r, 'user', v_d);
  return next is((o ->> 'invoice_date', o ->> 'due_date'), (v_p::text, (v_p + 30)::text), 'a back-dated invoice is due 30 days after ITS date');
  -- a supplier without terms: due on the invoice date
  s := tests.pin_save(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', s0, 'lines', jsonb_build_array(tests.pin_l(a, 1, 10))));
  return next is((s -> 'due_date', s ->> 'effective_due_date'), ('null'::jsonb, td::text), 'no terms: automatic, effective_due_date = the date (as the aging counts it)');
  o := tests.pin_post(r, 'user', (s ->> 'id')::uuid);
  return next is((o -> 'due_date', tests.pdue_due((s ->> 'id')::uuid)), ('null'::jsonb, null::date),
                 'no terms: the post stores no due date (as sales_invoice_post; as before M2 the aging counts it due on its date)');
  -- a supplier without terms, a date chosen for this invoice: stored and kept
  s := tests.pin_save(r, 'user', jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', s0, 'due_date', (td + 15)::text,
         'lines', jsonb_build_array(tests.pin_l(a, 1, 10))));
  o := tests.pin_post(r, 'user', (s ->> 'id')::uuid);
  return next is((o ->> 'due_date', tests.pdue_due((s ->> 'id')::uuid)), ((td + 15)::text, td + 15), 'no terms, a chosen date: stored by the post');
  -- a fully paid invoice gets a due date too (nothing is owed; the column is still the invoice's term)
  o := tests.pin_posted(r, tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)),
         jsonb_build_object('payments', jsonb_build_array(jsonb_build_object('method', 'cash', 'amount', 10)))));
  return next is((o ->> 'balance_due')::numeric, 0::numeric, 'a paid invoice owes nothing');
  return next is(o ->> 'due_date', (td + 30)::text, '... and still has its due date');
end $$;

-- ------------------------------------------------------------------ pdue_04 an explicit due date
create or replace function tests.test_pdue_04_explicit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue04@x.test'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date; s jsonb; o jsonb;
begin
  s := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', (td + 7)::text)));
  return next is((s ->> 'due_date', s ->> 'effective_due_date'), ((td + 7)::text, (td + 7)::text), 'a due date sent is stored and is the effective one');
  return next is(tests.pdue_due((s ->> 'id')::uuid), td + 7, '... in the column');
  o := tests.pin_post(r, 'user', (s ->> 'id')::uuid);
  return next is(o ->> 'due_date', (td + 7)::text, 'the post keeps it (not the supplier''s 30 days)');
  s := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('invoice_date', td, 'due_date', td)));
  o := tests.pin_post(r, 'user', (s ->> 'id')::uuid);
  return next is(o ->> 'due_date', td::text, 'due on the invoice date itself (cash terms on a credit supplier) is allowed');
  s := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', (td + 3650)::text)));
  return next is(s ->> 'due_date', (td + 3650)::text, 'up to 3,650 days after the date (the longest supplier terms)');
end $$;

-- ------------------------------------------------------------------ pdue_05 validation
create or replace function tests.test_pdue_05_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date;
  v_p date := td - 40; v_d uuid; e jsonb; x record;
begin
  for x in select * from (values
      ('"01/02/2026"'::jsonb, null::date, '[{"field":"due_date","code":"invalid"}]'::jsonb, 'not YYYY-MM-DD'),
      ('"2026-02-30"'::jsonb, null::date, '[{"field":"due_date","code":"invalid"}]'::jsonb, 'not a day of the calendar'),
      ('5'::jsonb, null::date, '[{"field":"due_date","code":"invalid"}]'::jsonb, 'a number'),
      ('true'::jsonb, null::date, '[{"field":"due_date","code":"invalid"}]'::jsonb, 'a boolean')) as t(v, d, want, label) loop
    return next is(tests.pdue_verrs(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', x.v))),
                   x.want, 'due_date ' || x.label || ': due_date/invalid');
  end loop;
  return next is(tests.pdue_verrs(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)),
                   jsonb_build_object('invoice_date', td - 5, 'due_date', (td - 6)::text))),
                 jsonb_build_array(jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', td - 5)),
                 'before the invoice date: due_date/before_invoice_date {invoice_date}');
  return next is(tests.pdue_verrs(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', (td - 1)::text))),
                 jsonb_build_array(jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', td)),
                 'no invoice date (= the day of the post, today): before today is refused');
  return next is(tests.pdue_verrs(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)),
                   jsonb_build_object('invoice_date', td - 5, 'due_date', (td - 5 + 3651)::text))),
                 jsonb_build_array(jsonb_build_object('field', 'due_date', 'code', 'too_far', 'max', 3650)),
                 'more than 3,650 days after the date: due_date/too_far {max}');
  -- an invalid invoice date: only its own error (the due date is not judged against a date that is not one)
  return next is(tests.pdue_verrs(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)),
                   jsonb_build_object('invoice_date', 'x', 'due_date', (td - 400)::text))),
                 '[{"field":"invoice_date","code":"invalid"}]'::jsonb, 'an invalid invoice date: no due-date error on top');
  -- at post: a draft without a date whose due date is now before the day of the post (forced: the draft was saved on an earlier day)
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', td::text)));
  perform tests.as_postgres();
  update public.purchase_invoices set due_date = td - 1 where id = v_d;
  e := tests.pin_perr(r, 'user', v_d);
  return next is((e ->> 'code', e -> 'detail' -> 'errors'),
                 ('VALIDATION_FAILED'::text, jsonb_build_array(jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', td))),
                 'the post judges it again against the posted date: due_date/before_invoice_date');
  return next is((select status from public.purchase_invoices where id = v_d), 'draft', '... and writes nothing');
end $$;

-- ------------------------------------------------------------------ pdue_06 not sent stays; null = automatic; automatic follows date and supplier
create or replace function tests.test_pdue_06_not_sent_stays()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue06@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date;
  s60 uuid; v_d uuid; v_x uuid; s jsonb; o jsonb; e jsonb; v_req uuid := gen_random_uuid(); v_pl jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  s60 := (public.supplier_upsert(c, jsonb_build_object('name', 'مورد ستين', 'currency', 'SDG', 'payment_terms_days', 60)) ->> 'id')::uuid;
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', (td + 5)::text)));
  -- an update that does not send due_date keeps the stored one (even when the supplier changes)
  s := tests.pin_save(r, 'user', jsonb_build_object('id', v_d, 'warehouse_id', r ->> 'w', 'supplier_id', s60, 'lines', jsonb_build_array(tests.pin_l(a, 2, 10))));
  return next is((s ->> 'due_date', tests.pdue_due(v_d)::text), ((td + 5)::text, (td + 5)::text), 'not sent on an update: the explicit date stays');
  -- the kept date is judged against the new invoice date
  perform tests.dd_cover(c, td - 400);
  e := tests.pin_serr(r, 'user', jsonb_build_object('id', v_d, 'warehouse_id', r ->> 'w', 'supplier_id', s60, 'invoice_date', td,
         'lines', jsonb_build_array(tests.pin_l(a, 2, 10))));
  return next is(e, null::jsonb, 'the kept date is still on or after the invoice date: accepted');
  v_x := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)),
           jsonb_build_object('invoice_date', td - 20, 'due_date', (td - 10)::text)));
  return next is(tests.pdue_verrs(r, 'user', jsonb_build_object('id', v_x, 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'invoice_date', td - 5,
                   'lines', jsonb_build_array(tests.pin_l(a, 1, 10)))),
                 jsonb_build_array(jsonb_build_object('field', 'due_date', 'code', 'before_invoice_date', 'invoice_date', td - 5)),
                 'a new invoice date after the KEPT due date: due_date/before_invoice_date (the kept date is judged too)');
  return next is(tests.pdue_due(v_x), td - 10, '... and the draft is unchanged');
  -- null = back to automatic
  s := tests.pin_save(r, 'user', jsonb_build_object('id', v_d, 'warehouse_id', r ->> 'w', 'supplier_id', s60, 'due_date', null,
         'lines', jsonb_build_array(tests.pin_l(a, 2, 10))));
  return next is((s -> 'due_date', s ->> 'effective_due_date', tests.pdue_due(v_d)), ('null'::jsonb, (td + 60)::text, null::date),
                 'due_date null: automatic again (stored null), effective = the date + the NEW supplier''s 60 days');
  -- automatic and not sent: still automatic, follows the supplier changed back
  s := tests.pin_save(r, 'user', jsonb_build_object('id', v_d, 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'lines', jsonb_build_array(tests.pin_l(a, 2, 10))));
  return next is((s -> 'due_date', s ->> 'effective_due_date'), ('null'::jsonb, (td + 30)::text), 'automatic and not sent: it follows the supplier (30 days now)');
  o := tests.pin_post(r, 'user', v_d);
  return next is(o ->> 'due_date', (td + 30)::text, 'the post resolves the automatic date from the supplier and date of the post');
  -- a creation that does not send it: automatic (the older callers)
  s := tests.pin_save(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10))));
  return next is(s -> 'due_date', 'null'::jsonb, 'a creation without the key: automatic');
  -- the request hash covers the due date: same request id, another due date = request_id/conflict; the same payload = replayed
  v_pl := tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('request_id', v_req, 'due_date', (td + 9)::text));
  s := tests.pin_save(r, 'user', v_pl);
  o := tests.pin_save(r, 'user', v_pl);
  return next is((o ->> 'replayed', o ->> 'id', o ->> 'due_date'), ('true'::text, s ->> 'id', (td + 9)::text), 'the same request: replayed with its due date');
  return next is(tests.pdue_verrs(r, 'user', v_pl || jsonb_build_object('due_date', (td + 10)::text)), '[{"field":"request_id","code":"conflict"}]'::jsonb,
                 'the same request id with another due date: request_id/conflict');
end $$;

-- ------------------------------------------------------------------ pdue_07 immutable after posting
create or replace function tests.test_pdue_07_immutable()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); td date := (r ->> 'today')::date;
  v_d uuid; v_req uuid := gen_random_uuid(); o jsonb; e jsonb;
begin
  v_d := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(a, 1, 10)), jsonb_build_object('due_date', (td + 4)::text)));
  o := tests.pin_post(r, 'user', v_d, v_req);
  e := tests.pin_serr(r, 'user', jsonb_build_object('id', v_d, 'warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1', 'due_date', (td + 40)::text,
         'lines', jsonb_build_array(tests.pin_l(a, 1, 10))));
  return next is((e ->> 'code', e -> 'detail' ->> 'status'), ('DOCUMENT_NOT_DRAFT'::text, 'posted'::text), 'a posted invoice''s due date cannot be changed');
  return next is(tests.pdue_due(v_d), td + 4, '... it stays');
  o := tests.pin_post(r, 'user', v_d, v_req);
  return next is((o ->> 'replayed', o ->> 'due_date'), ('true'::text, (td + 4)::text), 'the replay of the post returns the same due date');
  -- changing the supplier's terms does not touch it
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_upsert(c, jsonb_build_object('id', r ->> 's1', 'payment_terms_days', 90));
  return next is(tests.pdue_due(v_d), td + 4, 'the supplier''s new terms do not move it');
  o := tests.pin_cancel(r, 'user', v_d);
  return next is((o ->> 'status', tests.pdue_due(v_d)), ('cancelled'::text, td + 4), 'the cancel keeps it');
end $$;

-- ------------------------------------------------------------------ pdue_08 the aging reads the stored date
create or replace function tests.test_pdue_08_aging()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); ci uuid := tests.tr_k(r, 'ci');
  td date := (r ->> 'today')::date; v_p date := td - 40; s1 uuid := tests.tr_k(r, 's1'); s0 uuid := tests.ppay_sup(r, 'مورد بلا مدة');
  v_old uuid; v_now uuid; v_x uuid; g jsonb; it jsonb;
begin
  perform tests.dd_cover(c, v_p - 5);
  -- s1 (30 days): an invoice 40 days old (due 10 days ago), one of today (due in 30 days), one with its own due date in 3 days
  v_old := tests.pin_draft(r, 'user', tests.pin_pl(r, 's1', jsonb_build_array(tests.pin_l(ci, 1, 100)), jsonb_build_object('invoice_date', v_p)));
  perform tests.pin_post(r, 'user', v_old);
  v_now := (tests.ppay_inv(r, s1, 1, 200) ->> 'id')::uuid;
  v_x := (tests.ppay_inv(r, s1, 1, 50, jsonb_build_object('due_date', (td + 3)::text)) ->> 'id')::uuid;
  g := tests.pdue_aging(r, s1);
  it := g -> 'items';
  return next is((select string_agg((x ->> 'due_date') || ':' || (x ->> 'days_past_due') || ':' || trim_scale((x ->> 'owed')::numeric), ' ' order by x ->> 'due_date')
                    from jsonb_array_elements(it) x),
                 format('%s:10:100 %s:-3:50 %s:-30:200', v_p + 30, td + 3, td + 30), 'the items are due on their stored dates (oldest first)');
  return next is(((g ->> 'd0_30')::numeric, (g ->> 'not_due')::numeric, (g ->> 'due_7d')::numeric), (100::numeric, 250::numeric, 150::numeric),
                 'd0_30 = the invoice 10 days overdue; due within 7 days = it + the one due in 3 days; not due = 250');
  -- the supplier's terms change to 0 days: no existing invoice moves
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_upsert(c, jsonb_build_object('id', s1, 'payment_terms_days', 0));
  g := tests.pdue_aging(r, s1);
  return next is((select string_agg((x ->> 'due_date') || ':' || (x ->> 'days_past_due'), ' ' order by x ->> 'due_date') from jsonb_array_elements(g -> 'items') x),
                 format('%s:10 %s:-3 %s:-30', v_p + 30, td + 3, td + 30), 'after the terms change to 0 days the items keep their due dates');
  return next is(((g ->> 'd0_30')::numeric, (g ->> 'not_due')::numeric, (g ->> 'due_7d')::numeric), (100::numeric, 250::numeric, 150::numeric),
                 '... and the buckets do not move (read from the terms, the old invoice would be 40 days overdue and all three due within 7 days)');
  -- and a terms change to 120 days does not make the overdue invoice current
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_upsert(c, jsonb_build_object('id', s1, 'payment_terms_days', 120));
  g := tests.pdue_aging(r, s1);
  return next is((g ->> 'd0_30')::numeric, 100::numeric, 'longer terms afterwards: the invoice 10 days overdue stays overdue');
  -- a new invoice takes the terms of its own day
  g := tests.ppay_inv(r, s1, 1, 10);
  return next is(g ->> 'due_date', (td + 120)::text, 'an invoice posted after the change takes the new 120 days');
  -- a supplier without terms: no due date stored; the invoice is due on its date (as before: days past due = today - its date)
  v_x := (tests.ppay_inv(r, s0, 1, 70) ->> 'id')::uuid;
  g := tests.pdue_aging(r, s0);
  return next is((g -> 'items' -> 0 -> 'due_date', g -> 'items' -> 0 ->> 'days_past_due', (g ->> 'due_7d')::numeric),
                 ('null'::jsonb, '0'::text, 70::numeric), 'no terms: no due date (as before M2), 0 days past due, within the 7 days');
  -- that supplier is given 30 days terms: the invoice without a stored date is due on its date + 30, exactly as before M2 (the sales mirror)
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.supplier_upsert(c, jsonb_build_object('id', s0, 'payment_terms_days', 30));
  g := tests.pdue_aging(r, s0);
  return next is((g -> 'items' -> 0 ->> 'due_date', g -> 'items' -> 0 ->> 'days_past_due', (g ->> 'not_due')::numeric, tests.pdue_due(v_x)),
                 ((td + 30)::text, '-30'::text, 70::numeric, null::date), '... later given 30 days terms: due on its date + 30 as before M2, nothing stored');
  return query select * from tests.ppay_ties(c, 'pdue_08: ');
end $$;
-- ------------------------------------------------------------------ pdue_09 a supplier WITHOUT terms: the oldest-debt-first order is today's
-- (review finding 1: an automatic due date of such an invoice stays null, as before M2 and as on the sales side, so his invoices keep their
-- place by date among his credit lines without a due date: the on-account window, the automatic plan, the aging and the opening undo do not move)
create or replace function tests.test_pdue_09_no_terms_order()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ppay_new('pdue09@x.test'); c uuid := tests.tr_k(r, 'company'); td date := (r ->> 'today')::date;
  s0 uuid := tests.ppay_sup(r, 'مورد بلا مدة'); op jsonb; v_od date; v_i1 uuid; v_i2 uuid; v_cr uuid; g jsonb; e jsonb;
begin
  perform tests.dd_cover(c, td - 70);
  perform tests.as_user(tests.tr_k(r, 'user'));
  op := public.supplier_opening_set(c, jsonb_build_object('request_id', gen_random_uuid(), 'supplier_id', s0, 'branch_id', r ->> 'main',
          'lines', jsonb_build_array(jsonb_build_object('amount', 500))));
  -- the opening is dated the first day of the current fiscal year; early in a year that is after the invoice of 40 days ago, so it is moved
  -- back 60 days to keep the scenario the same on every day of the year (its order by date is the point)
  v_od := least((op ->> 'entry_date')::date, td - 60);
  perform tests.as_postgres();
  -- (the entries' balance checks are deferred: run them now so the tables can be altered, then defer them again, their declared mode)
  set constraints public.journal_entries_balanced, public.journal_lines_balanced immediate;
  alter table public.journal_entries disable trigger user;
  alter table public.journal_lines disable trigger user;
  alter table public.supplier_openings disable trigger user;
  update public.journal_entries set entry_date = v_od where company_id = c and id = (op ->> 'entry_id')::uuid;
  update public.journal_lines set entry_date = v_od where company_id = c and entry_id = (op ->> 'entry_id')::uuid;
  update public.supplier_openings set entry_date = v_od where company_id = c and id = (op ->> 'id')::uuid;
  alter table public.journal_entries enable trigger user;
  alter table public.journal_lines enable trigger user;
  alter table public.supplier_openings enable trigger user;
  set constraints public.journal_entries_balanced, public.journal_lines_balanced deferred;
  select l.id into v_cr from public.journal_lines l where l.company_id = c and l.entry_id = (op ->> 'entry_id')::uuid and l.party_id = s0;
  v_i1 := (tests.ppay_inv(r, s0, 10, 100, jsonb_build_object('invoice_date', td - 40)) ->> 'id')::uuid;
  v_i2 := (tests.ppay_inv(r, s0, 3, 100) ->> 'id')::uuid;
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s0, 'cash_account_id', r ->> 'box', 'amount', 400, 'allocations', '[]'::jsonb));
  -- the open items: the advance on account went to the OLDEST debt by date, the opening (no due date anywhere, as before M2)
  perform tests.as_postgres();
  return next is((select string_agg(o.kind || ':' || case o.doc_id when v_cr then 'opening' when v_i1 then 'inv1' when v_i2 then 'inv2' else '?' end
                                    || ':' || coalesce(o.due_date::text, '-') || ':' || trim_scale(o.owed), ' ' order by o.due_date nulls last, o.doc_date, o.doc_id)
                    from private.supplier_open_items(c, s0) o),
                 'credit:opening:-:100 invoice:inv1:-:1000 invoice:inv2:-:300',
                 'no terms: the invoices have no due date (as before M2); the 400 on account took the opening first: it owes 100, the invoices 1000 and 300');
  g := tests.pdue_aging(r, s0);
  return next is(((g ->> 'not_due')::numeric, (g ->> 'd0_30')::numeric, (g ->> 'd31_60')::numeric, (g ->> 'due_7d')::numeric, (g ->> 'overdue')::numeric),
                 (400::numeric, 0::numeric, 1000::numeric, 1300::numeric, 1000::numeric),
                 'the aging as before M2: not due 400 (the opening 100 + today''s 300), 31-60 days 1000, due within 7 days 1300, overdue 1000');
  return next is((select string_agg(coalesce(x ->> 'due_date', '-') || ':' || (x ->> 'days_past_due') || ':' || trim_scale((x ->> 'owed')::numeric), ' ' order by k)
                    from jsonb_array_elements(g -> 'items') with ordinality as t(x, k)),
                 '-:0:100 -:40:1000 -:0:300',
                 '... its items: the opening, then the invoices by date, each due on its own date (days past due 0, 40, 0)');
  -- the opening was touched by the payment on account: its undo is still refused
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.supplier_opening_undo(%L, %L, 'x')$q$, c, op ->> 'id'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"opening_id","code":"not_reversible","reason":"paid"}]'::jsonb,
                 'the 400 on account was applied to the opening: its undo is refused (as before M2)');
  -- an automatic payment of 600: the opening's 100 first, then 500 to the older invoice
  perform tests.ppay_pay(r, 'acc_u', jsonb_build_object('supplier_id', s0, 'cash_account_id', r ->> 'box', 'amount', 600));
  perform tests.as_postgres();
  return next is((tests.ppay_owed(c, s0, v_cr), tests.ppay_owed(c, s0, v_i1), tests.ppay_owed(c, s0, v_i2)), (0::numeric, 500::numeric, 300::numeric),
                 'an automatic payment of 600: 100 to the opening, 500 to the invoice of 40 days ago, nothing to today''s');
  return query select * from tests.ppay_ties(c, 'pdue_09: ');
end $$;
