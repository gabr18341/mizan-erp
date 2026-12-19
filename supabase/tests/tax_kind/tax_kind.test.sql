-- T006 M1 (migration 20270121000001): the kind of a tax (taxes.kind: standard | zero | exempt), tax_upsert's kind key and the supplies split of
-- report_tax.
--   taxk_01 the column: default 'standard', not null, the two checks (an unknown kind; a zero-rated / exempt tax with a rate); an existing row
--           keeps working
--   taxk_02 tax_upsert: create with each kind and without one; invalid kinds; rate and kind that disagree (the error names the right field);
--           a key not sent stays unchanged (absent and json null); permissions; audit
--   taxk_03 report_tax supplies: sales invoices, a cancelled invoice, a sales return, purchase invoices (SDG and USD), a cancelled purchase
--           invoice, a goods purchase return and a supplier credit note, split by kind; rows and totals unchanged; a line taxed above 0 stays
--           standard after its tax changes kind; branch scope; a window without documents
--   taxk_04 dates: an invoice of last year cancelled this year counts in last year's window and comes off in this year's
--   taxk_05 cost confidentiality: a caller without inventory.cost.view gets the sales figures and purchases = null; the owner gets both; the
--           report's permission is unchanged
--   taxk_06 (fix round 1) the split on the harder documents, exact figures: a USD sales invoice, an invoice-level discount, a tax-inclusive
--           line, a POS invoice, a sales return without an invoice, documents of branch B (the branch filter, and a member scoped to B)
--   taxk_07 (fix round 1, decision D) the kind of a used tax is locked: refused when a posted or a draft document of each kind names it
--           (sales invoice, sales return, purchase invoice, purchase return line, supplier credit note); the same kind, the other keys and
--           the rate still pass; a tax named only by a quote or an item, or by nothing, changes kind; a past window does not move
-- Helpers: sales/invoices.test.sql (tests.sinv_*), sales_returns/returns.test.sql (tests.sret_*), purchases_orders/orders.test.sql (tests.po_new),
-- purchases_returns/returns.test.sql (tests.prt_*), inventory/transfers.test.sql (tests.tr_k), inventory/stock_vouchers_dates.test.sql (tests.dd_*),
-- accounting/accounts.test.sql (tests.acc_new_company), accounting/taxes_opening.test.sql (tests.ob_errs) and accounting/accounts.test.sql (tests.acc_err);
-- taxk_06 and taxk_07: pos/sync.test.sql and pos/server_fixes.test.sql (tests.pos_*), sales_quotes/invoices_quotes.test.sql (tests.sinv_q*).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- "field:code,..." of the VALIDATION_FAILED errors a statement raises ('' when it succeeds)
create or replace function tests.taxk_errs(p_sql text)
returns text language plpgsql as $$
begin
  return tests.ob_errs(jsonb_build_object('errors', tests.acc_err(p_sql)));
end $$;

-- one figure of report_tax's supplies: side 'sales' | 'purchases', kind 'standard' | 'zero' | 'exempt'
create or replace function tests.taxk_sup(j jsonb, p_side text, p_kind text)
returns numeric language sql immutable as $$ select (j -> 'supplies' -> p_side ->> p_kind)::numeric $$;

-- report_tax as the owner of the fixture for a window (and optional branches)
create or replace function tests.taxk_rep(r jsonb, p_from date, p_to date, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return public.report_tax(tests.tr_k(r, 'company'), jsonb_build_object('from', p_from, 'to', p_to) || coalesce(p_extra, '{}'::jsonb));
end $$;

-- a tax created by the owner of the fixture; returns its id
create or replace function tests.taxk_tax(r jsonb, p_tax jsonb)
returns uuid language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  return (public.tax_upsert(tests.tr_k(r, 'company'), p_tax) ->> 'id')::uuid;
end $$;

-- the id of line n of a purchase invoice
create or replace function tests.taxk_pline(p_inv uuid, p_n int)
returns uuid language plpgsql as $$
begin
  perform tests.as_postgres();
  return (select id from public.purchase_invoice_lines where invoice_id = p_inv and line_no = p_n);
end $$;

-- ------------------------------------------------------------------ taxk_01 the column and its checks
create or replace function tests.test_taxk_01_column()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('taxk1@x.test'); c uuid := (r ->> 'company')::uuid; v_id uuid;
begin
  return next has_column('public', 'taxes', 'kind', 'taxes.kind exists');
  return next col_type_is('public', 'taxes', 'kind', 'text', 'taxes.kind is text');
  return next col_not_null('public', 'taxes', 'kind', 'taxes.kind is not null');
  return next col_default_is('public', 'taxes', 'kind', 'standard', 'taxes.kind defaults to standard');

  perform tests.as_postgres();
  -- a row written without the column (as every caller before M1 did) is standard
  insert into public.taxes (company_id, name_ar, rate) values (c, 'قديمة', 15) returning id into v_id;
  return next is((select kind from public.taxes where id = v_id), 'standard', 'a row inserted without kind is standard');
  return next lives_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'صفرية', 0, 'zero')$q$, c), 'zero with rate 0');
  return next lives_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'معفاة', 0, 'exempt')$q$, c), 'exempt with rate 0');
  return next lives_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'صفر عادية', 0, 'standard')$q$, c),
    'a standard tax may carry rate 0');
  return next throws_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'x', 0, 'other')$q$, c),
    '23514', null, 'an unknown kind is refused by the table');
  return next throws_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'x', 0, 'Zero')$q$, c),
    '23514', null, 'kinds are lower case');
  return next throws_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'x', 0, null)$q$, c),
    '23502', null, 'kind may not be null');
  return next throws_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'x', 5, 'zero')$q$, c),
    '23514', null, 'a zero-rated tax with a rate is refused by the table');
  return next throws_ok(format($q$insert into public.taxes (company_id, name_ar, rate, kind) values (%L, 'x', 0.0001, 'exempt')$q$, c),
    '23514', null, 'an exempt tax with any rate is refused by the table');
  return next throws_ok(format($q$update public.taxes set kind = 'exempt' where id = %L$q$, v_id),
    '23514', null, 'a 15%% tax cannot become exempt in the table');
  return next is((select count(*)::int from pg_constraint where conrelid = 'public.taxes'::regclass
                   and conname in ('taxes_kind_check', 'taxes_kind_rate_check')), 2, 'both checks are named constraints');
end $$;

-- ------------------------------------------------------------------ taxk_02 tax_upsert
create or replace function tests.test_taxk_02_tax_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('taxk2@x.test'); c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_acct uuid := tests.create_user('taxk2a@x.test'); v_cash uuid := tests.create_user('taxk2c@x.test');
  v_std uuid; v_zero uuid; v_ex uuid; v_def uuid; v_t public.taxes;
begin
  perform tests.set_claims(v_owner);
  -- create
  v_def := (public.tax_upsert(c, '{"name_ar":"بلا نوع","rate":15}'::jsonb) ->> 'id')::uuid;
  return next is((select kind from public.taxes where id = v_def), 'standard', 'create without kind: standard');
  v_std := (public.tax_upsert(c, '{"name_ar":"قياسية","rate":15,"kind":"standard"}'::jsonb) ->> 'id')::uuid;
  return next is((select kind from public.taxes where id = v_std), 'standard', 'create standard');
  v_zero := (public.tax_upsert(c, '{"name_ar":"صفرية","rate":0,"kind":"zero"}'::jsonb) ->> 'id')::uuid;
  return next is((select kind from public.taxes where id = v_zero), 'zero', 'create zero-rated (rate 0)');
  v_ex := (public.tax_upsert(c, '{"name_ar":"معفاة","rate":0,"kind":"exempt","is_inclusive":true}'::jsonb) ->> 'id')::uuid;
  select * into v_t from public.taxes where id = v_ex;
  return next is(v_t.kind, 'exempt', 'create exempt (rate 0)');
  return next is(v_t.is_inclusive, true, '... the other keys as before');
  return next is((public.tax_upsert(c, '{"name_ar":"نوع فارغ","rate":0,"kind":null}'::jsonb) ->> 'id') is not null, true, 'create with kind json null lives');
  return next is((select kind from public.taxes where company_id = c and name_ar = 'نوع فارغ'), 'standard', '... and is standard');

  -- invalid kinds (nothing is written)
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":0,"kind":"other"}')$q$, c)), '-:kind:invalid', 'an unknown kind');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":0,"kind":"Zero"}')$q$, c)), '-:kind:invalid', 'kinds are lower case');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":0,"kind":""}')$q$, c)), '-:kind:invalid', 'an empty kind');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":0,"kind":1}')$q$, c)), '-:kind:invalid', 'a number');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":0,"kind":["zero"]}')$q$, c)), '-:kind:invalid', 'an array');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":101,"kind":"exempt"}')$q$, c)), '-:rate:invalid',
    'an invalid rate is reported alone (no kind_not_zero on top)');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"","rate":5,"kind":"bad"}')$q$, c)), '-:kind:invalid,-:name_ar:invalid',
    'every field error at once');

  -- rate and kind that disagree
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":5,"kind":"zero"}')$q$, c)), '-:rate:kind_not_zero',
    'create: zero-rated with a rate => the rate is wrong');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, '{"name_ar":"x","rate":0.5,"kind":"exempt"}')$q$, c)), '-:rate:kind_not_zero',
    'create: exempt with a rate => the rate is wrong');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt'))$q$, c, v_std)), '-:kind:rate_not_zero',
    'update: a 15%% tax made exempt without a rate => the kind is wrong');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 5))$q$, c, v_zero)), '-:rate:kind_not_zero',
    'update: a rate on a zero-rated tax => the rate is wrong');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 5, 'kind', 'zero'))$q$, c, v_std)), '-:rate:kind_not_zero',
    'update: both sent and disagreeing => the rate');
  select * into v_t from public.taxes where id = v_std;
  return next is(v_t.kind || ' ' || trim_scale(v_t.rate)::text, 'standard 15', 'a refused update changes nothing');

  -- updates that agree
  perform public.tax_upsert(c, jsonb_build_object('id', v_std, 'rate', 0, 'kind', 'zero'));
  select * into v_t from public.taxes where id = v_std;
  return next is(v_t.kind || ' ' || trim_scale(v_t.rate)::text, 'zero 0', 'update: rate 0 and kind zero together');
  perform public.tax_upsert(c, jsonb_build_object('id', v_std, 'kind', 'standard'));
  return next is((select kind from public.taxes where id = v_std), 'standard', 'update: back to standard (rate 0 kept)');
  perform public.tax_upsert(c, jsonb_build_object('id', v_std, 'rate', 15));
  return next is((select trim_scale(rate)::text from public.taxes where id = v_std), '15', 'update: a standard tax takes a rate again');
  perform public.tax_upsert(c, jsonb_build_object('id', v_zero, 'kind', 'exempt'));
  return next is((select kind from public.taxes where id = v_zero), 'exempt', 'update: zero-rated to exempt (rate stays 0)');
  perform public.tax_upsert(c, jsonb_build_object('id', v_zero, 'kind', 'zero'));

  -- a key not sent stays unchanged
  perform public.tax_upsert(c, jsonb_build_object('id', v_ex, 'name_ar', 'معفاة جديدة'));
  select * into v_t from public.taxes where id = v_ex;
  return next is(v_t.kind, 'exempt', 'kind absent: unchanged');
  return next is(v_t.name_ar, 'معفاة جديدة', '... the name changed');
  perform public.tax_upsert(c, jsonb_build_object('id', v_ex, 'kind', null, 'is_active', false));
  select * into v_t from public.taxes where id = v_ex;
  return next is(v_t.kind, 'exempt', 'kind json null: unchanged');
  return next is(v_t.is_active, false, '... the flag changed');
  perform public.tax_upsert(c, jsonb_build_object('id', v_zero, 'rate', 0));
  return next is((select kind from public.taxes where id = v_zero), 'zero', 'rate 0 sent on a zero-rated tax: kind kept');
  perform public.tax_upsert(c, jsonb_build_object('id', v_ex, 'kind', 'exempt'));
  return next is((select kind from public.taxes where id = v_ex), 'exempt', 'the same kind sent again: no error');

  -- audit: the change of kind is in the row's audit trail
  return next ok(exists (select 1 from audit.log where company_id = c and table_name = 'taxes' and record_id = v_std and action = 'update'
                            and old_data ->> 'kind' = 'zero' and new_data ->> 'kind' = 'standard'), 'a change of kind is audited (old and new)');

  -- permissions: an accountant sets the kind, a cashier cannot; every member reads it
  perform tests.add_member(c, v_acct, 'accountant');
  perform tests.add_member(c, v_cash, 'cashier');
  perform tests.set_claims(v_acct);
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt'))$q$, c, v_zero), 'an accountant changes the kind');
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'zero'))$q$, c, v_zero),
    'P0001', 'INSUFFICIENT_PERMISSION', 'a cashier cannot');
  perform tests.as_user(v_cash);
  return next is((select kind from public.taxes where id = v_zero), 'exempt', 'a member reads the kind (RLS: members)');
  perform tests.as_anon();
  return next throws_ok($q$select kind from public.taxes$q$, '42501', null, 'anon reads no tax (no grant)');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ taxk_03 report_tax: the supplies split
create or replace function tests.test_taxk_03_report_split()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('taxk3@x.test'); c uuid := tests.tr_k(r, 'company');
  a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci');
  v_t date := tests.dd_today(); v_y1 date := make_date(extract(year from tests.dd_today())::int, 1, 1);
  v_std uuid; v_zero uuid; v_ex uuid; s1 jsonb; s3 jsonb; p1 jsonb; p3 jsonb; j jsonb; j0 jsonb; v_rows jsonb; v_tot jsonb;
begin
  v_std := tests.taxk_tax(r, '{"name_ar":"ضريبة 15","rate":15}');
  v_zero := tests.taxk_tax(r, '{"name_ar":"صفرية","rate":0,"kind":"zero"}');
  v_ex := tests.taxk_tax(r, '{"name_ar":"معفاة","rate":0,"kind":"exempt"}');

  j0 := tests.taxk_rep(r, v_y1, v_t);
  return next is(j0 -> 'supplies', '{"sales":{"standard":0,"zero":0,"exempt":0},"purchases":{"standard":0,"zero":0,"exempt":0}}'::jsonb,
    'no documents: every figure is 0');

  -- sales. S1: A1 2 x 25 zero-rated (50) + B1 2 x 40 exempt (80)
  perform tests.sinv_itax(r, 'a', v_zero);
  perform tests.sinv_itax(r, 'bi', v_ex);
  s1 := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25), tests.sinv_l(bi, 2, 40)));
  -- S2: A1 4 x 25 at 15% exclusive (net 100, tax 15)
  perform tests.sinv_itax(r, 'a', v_std);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 4, 25)), jsonb_build_array(tests.sinv_p('cash', 115)));
  -- S3: B1 1 x 40 exempt, cancelled the same day (in and out of the window)
  s3 := tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(bi, 1, 40)));
  perform tests.sinv_cancel(r, 'user', (s3 ->> 'id')::uuid);
  -- a sales return of 1 B1 of S1 (exempt, 40)
  perform tests.sret_post(r, 'user', tests.sret_pl((s1 ->> 'id')::uuid, jsonb_build_array(tests.sret_l(tests.sret_lid((s1 ->> 'id')::uuid, 2), 1)),
                                                 jsonb_build_array(tests.sinv_p('cash', 40))));

  -- purchases. P1 (SDG): A1 10 x 3 zero-rated (30), B1 2 x 5 exempt (10), C1 1 x 100 at 15% (100, input tax 15)
  p1 := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(a, 10, 3, jsonb_build_object('tax_id', v_zero)),
                                                  tests.prt_il(bi, 2, 5, jsonb_build_object('tax_id', v_ex)),
                                                  tests.prt_il(ci, 1, 100, jsonb_build_object('tax_id', v_std))));
  -- a goods return of 1 A1 of P1 (zero-rated, 3) and a credit note of 2 under the exempt tax
  perform tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p1 ->> 'id',
            'lines', jsonb_build_array(jsonb_build_object('original_line_id', tests.taxk_pline((p1 ->> 'id')::uuid, 1), 'qty', 1))));
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p1 ->> 'id', 'amount', 2, 'tax_id', v_ex));
  -- a credit note of 20 under the 15% tax (net 20, input tax 3 back): standard
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p1 ->> 'id', 'amount', 20, 'tax_id', v_std));
  -- P2 (USD supplier at 2650): A1 1 x 2 USD zero-rated => 5300 SDG
  perform tests.prt_inv(r, 's2', jsonb_build_array(tests.prt_il(a, 1, 2, jsonb_build_object('tax_id', v_zero))));
  -- P3: B1 1 x 7 exempt, cancelled
  p3 := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(bi, 1, 7, jsonb_build_object('tax_id', v_ex))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_invoice_cancel(c, (p3 ->> 'id')::uuid, 'خطأ');

  j := tests.taxk_rep(r, v_y1, v_t);
  return next is(tests.taxk_sup(j, 'sales', 'standard'), 100::numeric, 'sales standard: S2 net 100');
  return next is(tests.taxk_sup(j, 'sales', 'zero'), 50::numeric, 'sales zero-rated: S1 50');
  return next is(tests.taxk_sup(j, 'sales', 'exempt'), 40::numeric, 'sales exempt: S1 80 - the return 40 (+40 -40 for the cancelled S3)');
  return next is(tests.taxk_sup(j, 'purchases', 'standard'), 80::numeric, 'purchases standard: C1 100 - the credit note 20');
  return next is(tests.taxk_sup(j, 'purchases', 'zero'), 5327::numeric, 'purchases zero-rated: 30 - 3 returned + 2 USD x 2650');
  return next is(tests.taxk_sup(j, 'purchases', 'exempt'), 8::numeric, 'purchases exempt: 10 - the credit note 2 (+7 -7 for the cancelled P3)');
  -- the account rows and totals are what they were: output 15 (S2), input 15 (P1) - 3 (the credit note)
  return next is(tests.rp_t(j, 'output'), 15::numeric, 'totals.output unchanged: 15');
  return next is(tests.rp_t(j, 'input'), 12::numeric, 'totals.input unchanged: 12');
  return next is(tests.rp_t(j, 'net_payable'), 3::numeric, 'totals.net_payable unchanged: 3');
  return next is((select array_agg(k order by k) from jsonb_object_keys(j) k), array['from', 'rows', 'supplies', 'to', 'totals'],
    'the result keeps its keys and gains supplies only');
  v_rows := j -> 'rows'; v_tot := j -> 'totals';

  -- fix round 1 (decision D): the documents name the 15%% tax, so tax_upsert no longer lets its kind change (taxk_07 covers the lock); a row
  -- changed outside the RPC (the table allows rate 0 + exempt) still cannot move a line taxed above 0 out of the standard figure
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 0, 'kind', 'exempt'))$q$, c, v_std)),
    '-:kind:in_use', 'the kind of the used 15%% tax cannot change through tax_upsert');
  perform tests.as_postgres();
  update public.taxes set rate = 0, kind = 'exempt' where id = v_std;
  j := tests.taxk_rep(r, v_y1, v_t);
  return next is(tests.taxk_sup(j, 'sales', 'standard'), 100::numeric, 'second guard, frozen rate 15: S2 stays standard');
  return next is(tests.taxk_sup(j, 'sales', 'exempt'), 40::numeric, '... and is not counted as exempt');
  return next is(tests.taxk_sup(j, 'purchases', 'standard'), 80::numeric, 'frozen rate 15: C1 and the taxed credit note stay standard');
  return next is(tests.taxk_sup(j, 'purchases', 'exempt'), 8::numeric, '... and are not counted as exempt');
  return next is(j -> 'rows', v_rows, 'rows unchanged by a change of kind');
  return next is(j -> 'totals', v_tot, 'totals unchanged by a change of kind');

  -- branch scope: branch B alone holds no document
  j := tests.taxk_rep(r, v_y1, v_t, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b')));
  return next is(j -> 'supplies', '{"sales":{"standard":0,"zero":0,"exempt":0},"purchases":{"standard":0,"zero":0,"exempt":0}}'::jsonb,
    'branch B: every figure is 0');
  j := tests.taxk_rep(r, v_y1, v_t, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'main')));
  return next is(tests.taxk_sup(j, 'purchases', 'zero'), 5327::numeric, 'the main branch: the figures');
  -- a window without documents
  j := tests.taxk_rep(r, v_y1 - 365, v_y1 - 1);
  return next is(tests.taxk_sup(j, 'sales', 'zero') + tests.taxk_sup(j, 'sales', 'exempt') + tests.taxk_sup(j, 'purchases', 'zero'), 0::numeric,
    'last year''s window: 0');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ taxk_04 dates: a cancellation in a later year
create or replace function tests.test_taxk_04_cancel_later()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sinv_new('taxk4@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a');
  v_t date := tests.dd_today(); v_p date := tests.dd_pd(); v_y1 date := make_date(extract(year from tests.dd_today())::int, 1, 1);
  v_zero uuid; v_id uuid; j jsonb;
begin
  perform tests.dd_cover(c, v_p - 5);
  v_zero := tests.taxk_tax(r, '{"name_ar":"صفرية","rate":0,"kind":"zero"}');
  perform tests.sinv_itax(r, 'a', v_zero);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 25)), jsonb_build_array(tests.sinv_p('cash', 50)),
                                                    jsonb_build_object('invoice_date', v_p)));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.sinv_cancel(r, 'user', v_id);
  j := tests.taxk_rep(r, v_p, v_p);
  return next is(tests.taxk_sup(j, 'sales', 'zero'), 50::numeric, 'last year: the invoice counts on its date');
  j := tests.taxk_rep(r, v_y1, v_t);
  return next is(tests.taxk_sup(j, 'sales', 'zero'), -50::numeric, 'this year: the cancellation comes off on its date');
  j := tests.taxk_rep(r, v_p, v_t);
  return next is(tests.taxk_sup(j, 'sales', 'zero'), 0::numeric, 'both years: nothing');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ taxk_05 cost confidentiality of the purchases figures
create or replace function tests.test_taxk_05_cost_view()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('taxk5@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  v_t date := tests.dd_today(); v_y1 date := make_date(extract(year from tests.dd_today())::int, 1, 1);
  v_ext uuid := tests.create_user('ext.taxk5@x.test'); v_zero uuid; v_ex uuid; j jsonb; v_flt jsonb;
begin
  v_flt := jsonb_build_object('from', v_y1, 'to', v_t);
  perform tests.as_postgres();
  perform tests.add_member(c, v_ext, 'external_accountant');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'external_accountant', 'inventory.cost.view', false);
  v_zero := tests.taxk_tax(r, '{"name_ar":"صفرية","rate":0,"kind":"zero"}');
  v_ex := tests.taxk_tax(r, '{"name_ar":"معفاة","rate":0,"kind":"exempt"}');
  perform tests.sinv_itax(r, 'a', v_zero);
  perform tests.sinv_sell(r, jsonb_build_array(tests.sinv_l(a, 2, 25)));
  -- an exempt stock purchase: no tax line, so R24 does not refuse the report, and its net (10) is a cost
  perform tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(bi, 2, 5, jsonb_build_object('tax_id', v_ex))));

  perform tests.as_user(v_ext);
  j := public.report_tax(c, v_flt);
  return next ok(j ? 'rows' and j ? 'totals', 'a caller without inventory.cost.view is served');
  return next is(tests.taxk_sup(j, 'sales', 'zero'), 50::numeric, '... with the sales figures');
  return next is(j -> 'supplies' -> 'purchases', 'null'::jsonb, '... and purchases = null (the net of a stock purchase is its cost)');
  return next ok(position('10' in coalesce(j -> 'supplies' ->> 'purchases', '')) = 0, '... the purchase amount appears nowhere');
  j := tests.taxk_rep(r, v_y1, v_t);
  return next is(tests.taxk_sup(j, 'purchases', 'exempt'), 10::numeric, 'the owner gets the purchases figures');
  -- the report's own permission is unchanged
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next throws_ok(format($q$select public.report_tax(%L, %L::jsonb)$q$, c, v_flt), 'P0001', 'INSUFFICIENT_PERMISSION', 'a cashier still reads no tax report');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ taxk_06 (fix round 1) the split on the harder documents, exact figures
-- MAIN: D1 a USD invoice (A1 2 x 3.5 USD zero-rated, at 2650 => 18,550); D2 an invoice discount of 9 on A1 4 x 25 zero-rated + B1 2 x 40
-- exempt (shares 5 and 4 => 95 zero-rated, 76 exempt); D3 A1 1 x 115 under an INCLUSIVE 15% tax (net 100, tax 15: standard 100); D5 a POS
-- invoice of the service SV 1 x 1,000 exempt; D6 a return without an invoice of A1 1 x 25 zero-rated (-25).
-- BRANCH B: D4 a sales invoice from WB, A1 3 x 20 exempt (60, on credit); D7 a purchase invoice into WB, B1 2 x 5 zero-rated (10).
create or replace function tests.test_taxk_06_split_edge_cases()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('taxk6@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  v_t date := tests.dd_today(); v_y1 date := make_date(extract(year from tests.dd_today())::int, 1, 1);
  v_inc uuid; v_zero uuid; v_ex uuid; v_s1 uuid; v_id uuid; i jsonb; o jsonb; j jsonb;
begin
  perform tests.tr_stock(r, 'wb', 'a', 20, 10);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s1 := (public.supplier_upsert(c, '{"name":"مورد ب","currency":"SDG"}'::jsonb) ->> 'id')::uuid;
  r := r || jsonb_build_object('s1', v_s1);
  v_inc := tests.taxk_tax(r, '{"name_ar":"شاملة 15","rate":15,"is_inclusive":true}');
  v_zero := tests.taxk_tax(r, '{"name_ar":"صفرية","rate":0,"kind":"zero"}');
  v_ex := tests.taxk_tax(r, '{"name_ar":"معفاة","rate":0,"kind":"exempt"}');

  -- D1: a USD invoice of the dollar customer, on credit (a sales line carries its item's tax: each document sets it first)
  perform tests.sinv_itax(r, 'a', v_zero);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 2, 3.5)),
            jsonb_build_array(tests.sinv_p('credit', 7, jsonb_build_object('currency', 'USD'))), jsonb_build_object('customer_id', r ->> 'cu')));
  o := tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select currency || ':' || trim_scale(exchange_rate)::text from public.sales_invoices where id = v_id), 'USD:2650', 'D1 is a USD invoice at 2650');
  -- D2: an invoice discount of 9 over 180
  perform tests.sinv_itax(r, 'bi', v_ex);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 4, 25), tests.sinv_l(bi, 2, 40)),
            jsonb_build_array(tests.sinv_p('cash', 171)), jsonb_build_object('discount', 9)));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select string_agg(trim_scale(header_discount)::text || '/' || trim_scale(net)::text, ' ' order by line_no) from public.sales_invoice_lines where invoice_id = v_id),
    '5/95 4/76', 'D2 shares the invoice discount 5 and 4: nets 95 and 76');
  -- D3: a tax-inclusive line
  perform tests.sinv_itax(r, 'a', v_inc);
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 115)),
            jsonb_build_array(tests.sinv_p('cash', 115))));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select trim_scale(net)::text || '+' || trim_scale(tax_amount)::text from public.sales_invoice_lines where invoice_id = v_id), '100+15',
    'D3 inclusive: net 100 and tax 15 inside the 115');
  -- D4: branch B, on credit
  perform tests.sinv_itax(r, 'a', v_ex);
  v_id := tests.sinv_draft(r, 'user', jsonb_build_object('warehouse_id', r ->> 'wb', 'customer_id', r ->> 'cc',
            'lines', jsonb_build_array(tests.sinv_l(a, 3, 20)), 'payments', jsonb_build_array(tests.sinv_p('credit', 60))));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return next is((select branch_id from public.sales_invoices where id = v_id), tests.tr_k(r, 'b'), 'D4 belongs to branch B');
  -- D5: a POS invoice (the device names the exempt tax of the service)
  perform tests.sinv_itax(r, 'sv', v_ex);
  i := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'sv'), 1, 1000, jsonb_build_object('tax_id', v_ex, 'tax_amount', 0, 'line_total', 1000))), 1000);
  o := tests.pos_sync(r, 'cash_u', 't1', tests.pos_seq('invoice', i));
  return next is(tests.pos_st(o), 'posted', 'D5 the POS invoice is posted');
  perform tests.as_postgres();
  return next ok((select terminal_id is not null from public.sales_invoices where id = (i ->> 'client_uuid')::uuid), '... from the terminal');
  -- D6: a return without an invoice
  perform tests.sinv_itax(r, 'a', v_zero);
  o := tests.sret_post(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', r ->> 'w',
            'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 25))));
  return next is(o ->> 'original_invoice_id', null, 'D6 is a return without an invoice');
  -- D7: a purchase into branch B
  perform tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(bi, 2, 5, jsonb_build_object('tax_id', v_zero))), jsonb_build_object('warehouse_id', r ->> 'wb'));

  j := tests.taxk_rep(r, v_y1, v_t);
  return next is(j -> 'supplies', '{"sales":{"standard":100,"zero":18620,"exempt":1136},"purchases":{"standard":0,"zero":10,"exempt":0}}'::jsonb,
    'every branch: sales zero 18,550 + 95 - 25, exempt 76 + 60 + 1,000, standard 100 (the inclusive line net of its tax); purchases zero 10');
  return next is(tests.rp_t(j, 'output'), 15::numeric, '... the inclusive line''s 15 is the output tax');
  j := tests.taxk_rep(r, v_y1, v_t, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'main')));
  return next is(j -> 'supplies', '{"sales":{"standard":100,"zero":18620,"exempt":1076},"purchases":{"standard":0,"zero":0,"exempt":0}}'::jsonb,
    'MAIN alone: without D4 and D7');
  j := tests.taxk_rep(r, v_y1, v_t, jsonb_build_object('branch_ids', jsonb_build_array(r ->> 'b')));
  return next is(j -> 'supplies', '{"sales":{"standard":0,"zero":0,"exempt":60},"purchases":{"standard":0,"zero":10,"exempt":0}}'::jsonb,
    'branch B alone: D4 and D7');
  -- a member scoped to branch B (branch manager: reports.profit.view and inventory.cost.view) sees branch B only, filter or not
  perform tests.as_user(tests.tr_k(r, 'bm_u'));
  j := public.report_tax(c, jsonb_build_object('from', v_y1, 'to', v_t));
  return next is(j -> 'supplies', '{"sales":{"standard":0,"zero":0,"exempt":60},"purchases":{"standard":0,"zero":10,"exempt":0}}'::jsonb,
    'the manager of branch B: branch B''s figures only');
  j := public.report_tax(c, jsonb_build_object('from', v_y1, 'to', v_t, 'branch_ids', jsonb_build_array(r ->> 'main')));
  return next is(j -> 'supplies', '{"sales":{"standard":0,"zero":0,"exempt":0},"purchases":{"standard":0,"zero":0,"exempt":0}}'::jsonb,
    '... and asking for MAIN gives nothing (the branches asked for are kept inside the member''s scope, as for every report)');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ taxk_07 (fix round 1, decision D) the kind of a used tax is locked
create or replace function tests.test_taxk_07_kind_locked_when_used()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.po_new('taxk7@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi');
  ci uuid := tests.tr_k(r, 'ci'); v_t date := tests.dd_today(); v_y1 date := make_date(extract(year from tests.dd_today())::int, 1, 1);
  v_post uuid; v_zpost uuid; v_draft uuid; v_pdraft uuid; v_cn uuid; v_ret uuid; v_pret uuid; v_quote uuid; v_item uuid; v_free uuid;
  v_id uuid; p1 jsonb; j1 jsonb; j jsonb; v_t2 public.taxes;
begin
  v_post := tests.taxk_tax(r, '{"name_ar":"قياسية مرحلة","rate":15}');
  v_zpost := tests.taxk_tax(r, '{"name_ar":"صفرية مرحلة","rate":0,"kind":"zero"}');
  v_draft := tests.taxk_tax(r, '{"name_ar":"صفرية في مسودة","rate":0,"kind":"zero"}');
  v_pdraft := tests.taxk_tax(r, '{"name_ar":"معفاة في مسودة شراء","rate":0,"kind":"exempt"}');
  v_cn := tests.taxk_tax(r, '{"name_ar":"معفاة في إشعار دائن","rate":0,"kind":"exempt"}');
  v_ret := tests.taxk_tax(r, '{"name_ar":"صفرية في مرتجع","rate":0,"kind":"zero"}');
  v_pret := tests.taxk_tax(r, '{"name_ar":"معفاة في مرتجع شراء","rate":0,"kind":"exempt"}');
  v_quote := tests.taxk_tax(r, '{"name_ar":"صفرية في عرض سعر","rate":0,"kind":"zero"}');
  v_item := tests.taxk_tax(r, '{"name_ar":"صفرية للصنف","rate":0,"kind":"zero"}');
  v_free := tests.taxk_tax(r, '{"name_ar":"غير مستخدمة","rate":10}');

  -- posted: a sales invoice (A1 4 x 25 at 15%: standard 100; B1 2 x 40 zero-rated: 80); a sales line carries its item's tax
  perform tests.sinv_itax(r, 'a', v_post);
  perform tests.sinv_itax(r, 'bi', v_zpost);
  perform tests.sinv_post(r, 'user', tests.sinv_draft(r, 'user', tests.sinv_pl(r,
            jsonb_build_array(tests.sinv_l(a, 4, 25), tests.sinv_l(bi, 2, 40)),
            jsonb_build_array(tests.sinv_p('cash', 195)))));
  -- posted: a purchase invoice with no tax, a supplier credit note of 4 under v_cn, a goods return of 1 C1 of an invoice under v_pret
  p1 := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(ci, 2, 10)));
  perform tests.prt_post(r, 'user', jsonb_build_object('kind', 'price_credit', 'invoice_id', p1 ->> 'id', 'amount', 4, 'tax_id', v_cn));
  p1 := tests.prt_inv(r, 's1', jsonb_build_array(tests.prt_il(ci, 3, 10, jsonb_build_object('tax_id', v_pret))));
  perform tests.prt_post(r, 'user', jsonb_build_object('invoice_id', p1 ->> 'id',
            'lines', jsonb_build_array(jsonb_build_object('original_line_id', tests.taxk_pline((p1 ->> 'id')::uuid, 1), 'qty', 1))));
  -- posted: a sales return without an invoice under v_ret (A1 1 x 25: zero-rated -25)
  perform tests.sinv_itax(r, 'a', v_ret);
  perform tests.sret_post(r, 'user', jsonb_build_object('request_id', gen_random_uuid(), 'warehouse_id', r ->> 'w',
            'lines', jsonb_build_array(tests.sinv_l(a, 1, 25)), 'payments', jsonb_build_array(tests.sinv_p('cash', 25))));
  -- drafts only: a sales invoice under v_draft, a purchase invoice under v_pdraft
  perform tests.sinv_itax(r, 'a', v_draft);
  perform tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(a, 1, 25))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.purchase_invoice_save_draft(c, jsonb_build_object('warehouse_id', r ->> 'w', 'supplier_id', r ->> 's1',
            'lines', jsonb_build_array(tests.prt_il(bi, 1, 5, jsonb_build_object('tax_id', v_pdraft)))));
  -- not documents of the report: a quote line under v_quote, the default tax of an item
  perform tests.sinv_itax(r, 'a', v_quote);
  perform tests.sinv_qsave(r, 'user', tests.sinv_qp(r, jsonb_build_array(tests.sinv_l(a, 1, 25))));
  perform tests.sinv_itax(r, 'ci', v_item);
  perform tests.as_postgres();
  return next ok(exists (select 1 from public.sales_invoices i join public.sales_invoice_lines l on l.invoice_id = i.id where l.tax_id = v_draft and i.status = 'draft')
                 and exists (select 1 from public.purchase_invoices i join public.purchase_invoice_lines l on l.invoice_id = i.id where l.tax_id = v_pdraft and i.status = 'draft')
                 and exists (select 1 from public.sales_quote_lines where tax_id = v_quote)
                 and exists (select 1 from public.purchase_returns where tax_id = v_cn)
                 and exists (select 1 from public.purchase_return_lines where tax_id = v_pret)
                 and exists (select 1 from public.sales_return_lines where tax_id = v_ret),
    'the fixture: each tax is named where the test says');

  j1 := tests.taxk_rep(r, v_y1, v_t);
  return next is(j1 -> 'supplies', '{"sales":{"standard":100,"zero":55,"exempt":0},"purchases":{"standard":0,"zero":0,"exempt":16}}'::jsonb,
    'the window before any change: sales standard 100, zero 80 - 25 (drafts not counted); purchases exempt 30 - 10 returned - 4 credit note');

  -- refused: a change of kind on a tax a document names, posted or draft, of each kind of document
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 0, 'kind', 'exempt'))$q$, c, v_post)),
    '-:kind:in_use', 'a posted sales invoice line: refused, on the kind (and not on the rate)');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'zero'))$q$, c, v_post)),
    '-:kind:in_use', '... the kind alone: in_use, not rate_not_zero');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'standard'))$q$, c, v_zpost)),
    '-:kind:in_use', 'zero-rated to standard: refused too');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt'))$q$, c, v_draft)),
    '-:kind:in_use', 'a DRAFT sales invoice line: refused');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'zero'))$q$, c, v_pdraft)),
    '-:kind:in_use', 'a DRAFT purchase invoice line: refused');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'zero'))$q$, c, v_cn)),
    '-:kind:in_use', 'a supplier credit note (purchase_returns.tax_id): refused');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'zero'))$q$, c, v_pret)),
    '-:kind:in_use', 'a purchase return line: refused');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt'))$q$, c, v_ret)),
    '-:kind:in_use', 'a sales return line (no invoice): refused');
  return next is(tests.taxk_errs(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt', 'name_ar', ''))$q$, c, v_draft)),
    '-:kind:in_use,-:name_ar:invalid', 'reported with the other field errors');
  perform tests.as_postgres();
  return next is((select string_agg(t.kind, ',' order by x.n) from unnest(array[v_post, v_zpost, v_draft, v_pdraft, v_cn, v_pret, v_ret]) with ordinality x (id, n)
                    join public.taxes t on t.id = x.id), 'standard,zero,zero,exempt,exempt,exempt,zero',
    'every refused tax keeps its kind');

  -- still allowed on a used tax: the same kind, the other keys, and the rate of a standard tax (lines froze theirs)
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'standard', 'name_ar', 'قياسية 2', 'rate', 10))$q$, c, v_post),
    'the same kind sent again with a new name and rate: saved');
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'zero', 'is_active', false))$q$, c, v_draft),
    'the same kind on a draft''s tax: saved');
  perform tests.as_postgres();
  select * into v_t2 from public.taxes where id = v_post;
  return next is(v_t2.name_ar || ' ' || trim_scale(v_t2.rate)::text || ' ' || v_t2.kind, 'قياسية 2 10 standard', '... the name and rate changed, the kind kept');

  -- allowed: a tax named only by a quote, only by an item, or by nothing
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'exempt'))$q$, c, v_quote),
    'a tax only a quote names: the kind changes (a quote is not in the report)');
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'standard', 'rate', 5))$q$, c, v_item),
    'a tax only an item names as its default: the kind changes');
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'rate', 0, 'kind', 'zero'))$q$, c, v_free),
    'a tax nothing names: standard to zero-rated');
  return next lives_ok(format($q$select public.tax_upsert(%L, jsonb_build_object('id', %L, 'kind', 'standard', 'rate', 10))$q$, c, v_free),
    '... and back');
  perform tests.as_postgres();
  return next is((select string_agg(t.kind, ',' order by x.n) from unnest(array[v_quote, v_item, v_free]) with ordinality x (id, n)
                    join public.taxes t on t.id = x.id), 'exempt,standard,standard',
    'their kinds changed (quote: exempt, item: standard, unused: standard again)');

  -- the past window does not move: not by the refused changes, nor by the new rate of the used standard tax
  j := tests.taxk_rep(r, v_y1, v_t);
  return next is(j -> 'supplies', j1 -> 'supplies', 'the supplies of the window are what they were');
  return next is(j -> 'rows', j1 -> 'rows', '... the rows too');
  return next is(j -> 'totals', j1 -> 'totals', '... and the totals');
  perform tests.as_postgres();
end $$;
