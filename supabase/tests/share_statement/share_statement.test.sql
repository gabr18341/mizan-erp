-- T7-C (migration 20270122000005): a customer's account statement as a share link (كشف حساب العميل كرابط مشاركة), frozen when the link is
-- made: share_link_create(company, 'customer_statement', customer_id) stores a snapshot of the last 90 days (customer_statement) with the
-- seller's identity of that day; public_document_view returns the snapshot, never a live read; the link lives 7 days.
--   sst_00 the column and its checks (a snapshot only on a statement row, never branch scoped), the type check, the rate rule,
--          privileges unchanged, a POS device never registers a statement token; a statement row whose snapshot was cleared: NOT_FOUND
--   sst_01 a customer with two invoices and a receipt: the page's lines and closing balance are customer_statement's
--   sst_02 no line of another customer; nothing internal or private: no entry id, branch id, memo, description, cost, id, code, national ID
--   sst_03 a member without sales.customers.view, a branch-limited member (any customer), another company's customer: the very answer
--          of a customer that does not exist (NOT_FOUND); revoking is refused the same way
--   sst_04 two calls without a movement: one token; after a new receipt: a new token, the old one still shows its old balance
--   sst_05 a payment after the link is made changes nothing on the page; as_of is the day it was made
--   sst_06 a change of the company's profile after the link is made changes nothing on the page
--   sst_07 revoked: NOT_FOUND; expired (7 days, expires_at moved in the test): NOT_FOUND
--   sst_08 a statement is the WHOLE account or nothing (fix round 1): a branch-limited manager is refused NOT_FOUND, no row is written
--          and no rate hit is kept; an all-branches member's statement covers every branch (branch_scoped false)
--   sst_09 31 links in 10 minutes by one member: RATE_LIMITED (30 per 600 s per user); another member is not counted with him
--   sst_10 T7-A3b (20270122000004) is kept: an individual's invoice link names his numbers, his statement link {name} only
-- Helpers: sales/invoices.test.sql (tests.sinv_*), inventory (tests.tr_*, tests.inv_err), party_snapshot/helpers.test.sql (tests.psn_cust),
-- seller_snapshot/helpers.test.sql (tests.ssn_profile, tests.ssn_fill, tests.ssn_live, tests.ssn_keys).

-- the fixture: tests.sinv_new + stock of A in WB (branch B), a second customer `other`, a customer limited to the main branch `mainonly`,
-- an accountant of every branch `acc_u`
create or replace function tests.sst_new(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.sinv_new(p_email); v_other uuid; v_mainonly uuid; v_acc uuid := tests.create_user('acc.' || p_email);
begin
  perform tests.add_member(tests.tr_k(r, 'company'), v_acc, 'accountant', null);
  perform tests.tr_stock(r, 'wb', 'a', 50, 10);
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_other := (public.customer_upsert(tests.tr_k(r, 'company'), '{"name":"عميل آخر","currency":"SDG","credit_limit":100000}'::jsonb) ->> 'id')::uuid;
  v_mainonly := (public.customer_upsert(tests.tr_k(r, 'company'), jsonb_build_object('name', 'عميل الرئيسي', 'currency', 'SDG',
                   'credit_limit', 100000, 'branch_ids', jsonb_build_array(r ->> 'main'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return r || jsonb_build_object('other', v_other, 'mainonly', v_mainonly, 'acc_u', v_acc);
end $$;

-- a posted credit invoice of one unit of A at p_price for a customer, from warehouse p_wh (W: main branch, WB: branch B); its id
create or replace function tests.sst_sell(r jsonb, p_cust uuid, p_price numeric, p_wh text default 'w')
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  v_id := tests.sinv_draft(r, 'user', tests.sinv_pl(r, jsonb_build_array(tests.sinv_l(tests.tr_k(r, 'a'), 1, p_price)),
                                                    jsonb_build_array(tests.sinv_p('credit', p_price)),
                                                    jsonb_build_object('customer_id', p_cust, 'warehouse_id', r ->> p_wh)));
  perform tests.sinv_post(r, 'user', v_id);
  perform tests.as_postgres();
  return v_id;
end $$;

-- a posted customer receipt of p_amount into the main branch's cash box, by the owner; its id
create or replace function tests.sst_receipt(r jsonb, p_cust uuid, p_amount numeric)
returns uuid language plpgsql as $$
declare v uuid;
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v := (public.customer_receipt_post(tests.tr_k(r, 'company'), jsonb_build_object('request_id', gen_random_uuid(), 'customer_id', p_cust,
          'cash_account_id', r ->> 'box', 'amount', p_amount, 'currency', 'SDG')) ->> 'id')::uuid;
  perform tests.as_postgres();
  return v;
end $$;

-- a statement link made by a member (`p_user` a key of r), its token
create or replace function tests.sst_share(r jsonb, p_user text, p_cust uuid)
returns text language plpgsql as $$
declare t text;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  t := public.share_link_create(tests.tr_k(r, 'company'), 'customer_statement', p_cust);
  perform tests.as_postgres();
  return t;
end $$;

-- the refusal {code, detail} of share_link_create for a statement (null when it succeeds)
create or replace function tests.sst_cerr(r jsonb, p_user text, p_cust uuid)
returns jsonb language plpgsql as $$
declare e jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  e := tests.inv_err(format($q$select public.share_link_create(%L, 'customer_statement', %L)$q$, tests.tr_k(r, 'company'), p_cust));
  perform tests.as_postgres();
  return e;
end $$;

-- the public page of a token, as an anonymous visitor
create or replace function tests.sst_view(p_token text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_anon();
  v := public.public_document_view(p_token);
  perform tests.as_postgres();
  return v;
end $$;

-- the refusal of the public page of a token, as an anonymous visitor
create or replace function tests.sst_verr(p_token text)
returns jsonb language plpgsql as $$
declare e jsonb;
begin
  perform tests.as_anon();
  e := tests.inv_err(format($q$select public.public_document_view(%L)$q$, p_token));
  perform tests.as_postgres();
  return e;
end $$;

-- the company's date today (its time zone)
create or replace function tests.sst_today(r jsonb)
returns date language sql stable as $$
  select (now() at time zone co.timezone)::date from public.companies co where co.id = tests.tr_k(r, 'company') $$;

-- customer_statement of the last 90 days as a member (what the link must freeze)
create or replace function tests.sst_stmt(r jsonb, p_user text, p_cust uuid)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  v := public.customer_statement(tests.tr_k(r, 'company'), p_cust, tests.sst_today(r) - 90, null);
  perform tests.as_postgres();
  return v;
end $$;

-- the stored row of a token (as postgres)
create or replace function tests.sst_row(p_token text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_postgres();
  select to_jsonb(s) into v from private.share_links s where s.token = p_token;
  return v;
end $$;

-- ------------------------------------------------------------------ sst_00 structure
create or replace function tests.test_sst_00_structure()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst00@x.test'); c uuid := tests.tr_k(r, 'company'); v_inv uuid; e jsonb;
begin
  return next has_column('private', 'share_links', 'snapshot', 'sst_00: private.share_links has a snapshot column');
  return next col_type_is('private', 'share_links', 'snapshot', 'jsonb', 'sst_00: ... of type jsonb');
  return next is((select row(r2.key_type, r2.max_hits, r2.window_seconds)::text from private.rate_limit_rules r2 where r2.scope = 'rpc:share_statement'),
                 '(user,30,600)', 'sst_00: the rate rule rpc:share_statement is 30 per 600 s per user');
  -- the checks: a snapshot only on a statement row (which may have none: a cleanup can clear it), and never branch scoped
  return next lives_ok(format($q$insert into private.share_links (company_id, token, document_type, document_id) values (%L, %L, 'customer_statement', %L)$q$,
                              c, repeat('a', 43), r ->> 'cc'),
                       'sst_00: a statement row may have no snapshot (a cleared ledger copy)');
  return next is(tests.sst_verr(repeat('a', 43)), jsonb_build_object('code', 'NOT_FOUND', 'detail', null),
                 'sst_00: ... and its page is NOT_FOUND');
  return next throws_ok(format($q$insert into private.share_links (company_id, token, document_type, document_id, snapshot) values (%L, %L, 'customer_statement', %L, %L)$q$,
                               c, repeat('e', 43), r ->> 'cc', '{"document":{"branch_scoped":true}}'),
                        '23514', 'new row for relation "share_links" violates check constraint "share_links_snapshot_whole_check"',
                        'sst_00: a branch-scoped snapshot is refused by share_links_snapshot_whole_check');
  return next throws_ok(format($q$insert into private.share_links (company_id, token, document_type, document_id, snapshot) values (%L, %L, 'customer_statement', %L, '{}')$q$,
                               c, repeat('f', 43), r ->> 'cc'),
                        '23514', 'new row for relation "share_links" violates check constraint "share_links_snapshot_whole_check"',
                        'sst_00: ... and so is a snapshot that does not say branch_scoped false');
  v_inv := tests.sst_sell(r, tests.tr_k(r, 'cc'), 100);
  return next throws_ok(format($q$insert into private.share_links (company_id, token, document_type, document_id, snapshot) values (%L, %L, 'sales_invoice', %L, '{}')$q$,
                               c, repeat('b', 43), v_inv),
                        '23514', 'new row for relation "share_links" violates check constraint "share_links_snapshot_check"',
                        'sst_00: an invoice link with a snapshot is refused too');
  return next throws_ok(format($q$insert into private.share_links (company_id, token, document_type, document_id) values (%L, %L, 'customer_statemen', %L)$q$,
                               c, repeat('c', 43), r ->> 'cc'),
                        '23514', 'new row for relation "share_links" violates check constraint "share_links_document_type_check"',
                        'sst_00: the type check still refuses an unknown type');
  -- privileges as before
  return next ok(not has_function_privilege('anon', 'public.share_link_create(uuid, text, uuid)', 'execute')
                 and has_function_privilege('authenticated', 'public.share_link_create(uuid, text, uuid)', 'execute'),
                 'sst_00: share_link_create: authenticated only');
  return next ok(has_function_privilege('anon', 'public.public_document_view(text)', 'execute')
                 and not has_function_privilege('authenticated', 'public.public_document_view(text)', 'execute'),
                 'sst_00: public_document_view: anon only');
  return next ok(not has_function_privilege('authenticated', 'private.share_doc_visible(uuid, text, uuid)', 'execute')
                 and not has_function_privilege('anon', 'private.share_check_args(text, uuid)', 'execute'),
                 'sst_00: the private helpers stay closed');
  -- a POS device never registers a statement token (register_share_token: else false)
  e := tests.inv_err(format($q$select private.register_share_token(%L, 'customer_statement', %L, %L, %L)$q$, c, r ->> 'cc', repeat('d', 43), r ->> 'owner_m'));
  return next is(e ->> 'code', 'NOT_FOUND', 'sst_00: register_share_token refuses a statement: NOT_FOUND');
  -- an invoice link is unchanged: no snapshot, no expiry
  e := tests.sst_row(tests.ssn_share(r, 'user', 'sales_invoice', v_inv));
  return next ok(e -> 'snapshot' = 'null'::jsonb and e -> 'expires_at' = 'null'::jsonb, 'sst_00: an invoice link keeps no snapshot and no expiry');
end $$;

-- ------------------------------------------------------------------ sst_01 the statement of two invoices and a receipt
create or replace function tests.test_sst_01_lines_and_balance()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst01@x.test'); cc uuid := tests.tr_k(r, 'cc'); t text; v jsonb; s jsonb;
begin
  perform tests.sst_sell(r, cc, 100);
  perform tests.sst_sell(r, cc, 250);
  perform tests.sst_receipt(r, cc, 50);
  s := tests.sst_stmt(r, 'user', cc);
  t := tests.sst_share(r, 'user', cc);
  return next ok(t ~ '^[A-Za-z0-9_-]{43}$', 'sst_01: a statement link is a 43-character token');
  v := tests.sst_view(t);
  return next is(v ->> 'type', 'customer_statement', 'sst_01: the page is a customer statement');
  return next ok(v ? 'branch' and v -> 'branch' = 'null'::jsonb, 'sst_01: branch is null');
  return next is(jsonb_array_length(v -> 'lines'), 3, 'sst_01: three lines (two invoices and a receipt)');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, 300::numeric, 'sst_01: closing balance 100 + 250 - 50 = 300');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, (s ->> 'closing_balance')::numeric, 'sst_01: ... = customer_statement''s');
  return next is((v -> 'document' ->> 'opening_balance')::numeric, (s ->> 'opening_balance')::numeric, 'sst_01: opening balance = customer_statement''s');
  return next is((v -> 'document' ->> 'debit_total')::numeric, (s -> 'totals' ->> 'debit')::numeric, 'sst_01: debit total = customer_statement''s');
  return next is((v -> 'document' ->> 'credit_total')::numeric, (s -> 'totals' ->> 'credit')::numeric, 'sst_01: credit total = customer_statement''s');
  return next is(v -> 'lines',
                 (select jsonb_agg(jsonb_build_object('date', x -> 'entry_date', 'source_type', x -> 'source_type', 'number', x -> 'number',
                                                      'debit', x -> 'debit', 'credit', x -> 'credit', 'balance', x -> 'balance') order by o)
                    from jsonb_array_elements(s -> 'rows') with ordinality a(x, o)),
                 'sst_01: the lines are customer_statement''s rows, in order, with date, source type, number, debit, credit, balance');
  return next is(v -> 'document' -> 'from', to_jsonb(tests.sst_today(r) - 90), 'sst_01: from = the company''s today - 90 days');
  return next is(v -> 'document' -> 'to', to_jsonb(tests.sst_today(r)), 'sst_01: to = the company''s today');
  return next is(v -> 'document' ->> 'currency', 'SDG', 'sst_01: the customer''s currency');
  return next is(v -> 'document' -> 'truncated', 'false'::jsonb, 'sst_01: not truncated');
  return next is(v -> 'document' -> 'branch_scoped', 'false'::jsonb, 'sst_01: the owner''s statement is not branch scoped');
  return next is(v -> 'customer', jsonb_build_object('name', 'عميل آجل'), 'sst_01: customer: {name} exactly');
  return next is(v -> 'company', tests.ssn_live(tests.tr_k(r, 'company')), 'sst_01: company: the ten identity keys of the company''s row');
  return next is((tests.sst_row(t) ->> 'expires_at')::timestamptz, now() + interval '7 days', 'sst_01: the link expires 7 days after it is made');
  return next is((tests.sst_row(t) ->> 'created_by')::uuid, tests.tr_k(r, 'owner_m'), 'sst_01: created_by is the member who made it');
end $$;

-- ------------------------------------------------------------------ sst_02 nothing of another customer, nothing internal or private
create or replace function tests.test_sst_02_nothing_else()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sst_new('sst02@x.test'); c uuid := tests.tr_k(r, 'company'); v_cust uuid; v jsonb; k text; v_code text;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('77'));
  v_cust := tests.psn_cust(r, 'شركة النيل');
  perform tests.as_postgres();
  select code into v_code from public.customers where id = v_cust;
  perform tests.sst_sell(r, v_cust, 120);
  perform tests.sst_sell(r, tests.tr_k(r, 'other'), 777);
  perform tests.sst_sell(r, tests.tr_k(r, 'cc'), 888);
  perform tests.sst_receipt(r, tests.tr_k(r, 'other'), 66);
  v := tests.sst_view(tests.sst_share(r, 'user', v_cust));
  return next is(jsonb_array_length(v -> 'lines'), 1, 'sst_02: one line: the customer''s own invoice only');
  return next ok(strpos(v::text, '777') = 0 and strpos(v::text, '888') = 0 and strpos(v::text, '"66') = 0,
                 'sst_02: no amount of another customer anywhere');
  return next is(tests.ssn_keys(v), 'branch,company,customer,document,lines,type', 'sst_02: exactly the keys type, branch, company, customer, document, lines');
  return next is(tests.ssn_keys(v -> 'document'),
                 'as_of,branch_scoped,closing_balance,credit_total,currency,debit_total,from,opening_balance,to,truncated',
                 'sst_02: document: exactly as_of, from, to, currency, opening and closing balance, debit and credit totals, truncated, branch_scoped');
  return next is(tests.ssn_keys(v -> 'lines' -> 0), 'balance,credit,date,debit,number,source_type', 'sst_02: a line: exactly date, source_type, number, debit, credit, balance');
  return next is(v -> 'customer', jsonb_build_object('name', 'شركة النيل'), 'sst_02: customer: {name} exactly, even for a company');
  foreach k in array array['"entry_id"', '"branch_id"', '"memo"', '"description"', '"cost', '"id"', '"code"', '"customer_id"', '"line_no"',
                           '"created_by"', '"company_id"', '"rows"', '"totals"'] loop
    return next ok(strpos(v::text, k) = 0, format('sst_02: no key %s', k));
  end loop;
  return next ok(strpos(v::text, c::text) = 0 and strpos(v::text, v_cust::text) = 0 and strpos(v::text, v_code) = 0
                 and strpos(v::text, r ->> 'main') = 0 and strpos(v::text, r ->> 'owner_m') = 0,
                 'sst_02: no id of the company, the customer, a branch or a member, and not the customer''s code');
  foreach k in array array['NID-999', '0912345678', 'buyer@x.test', '300-111', 'CR-77', 'أحمد', 'الخرطوم بحري', 'national_id', 'iban', 'bank'] loop
    return next ok(strpos(v::text, k) = 0, format('sst_02: nothing private of the customer: no %s', k));
  end loop;
end $$;

-- ------------------------------------------------------------------ sst_03 no existence oracle
create or replace function tests.test_sst_03_not_found_alike()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sst_new('sst03@x.test'); r2 jsonb := tests.sst_new('sst03b@x.test'); cc uuid := tests.tr_k(r, 'cc'); want jsonb; e jsonb;
begin
  perform tests.sst_sell(r, cc, 100);
  perform tests.sst_sell(r, tests.tr_k(r, 'mainonly'), 100);
  want := tests.sst_cerr(r, 'user', gen_random_uuid());
  return next is(want, jsonb_build_object('code', 'NOT_FOUND', 'detail', null), 'sst_03: a customer that does not exist: NOT_FOUND, no detail');
  return next is(tests.sst_cerr(r, 'cash_u', cc), want, 'sst_03: a member without sales.customers.view (cashier): the same answer');
  return next is(tests.sst_cerr(r, 'km_u', cc), want, 'sst_03: a storekeeper: the same answer');
  return next is(tests.sst_cerr(r, 'bm_u', tests.tr_k(r, 'mainonly')), want, 'sst_03: a branch-B manager, a customer of the main branch only: the same answer');
  return next is(tests.sst_cerr(r, 'bm_u', cc), want, 'sst_03: a branch-B manager, a customer of every branch: the same answer (whole account or nothing)');
  return next is(tests.sst_cerr(r, 'user', tests.tr_k(r2, 'cc')), want, 'sst_03: another company''s customer: the same answer');
  -- revoking follows share_doc_visible
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  e := tests.inv_err(format($q$select public.share_link_revoke(%L, 'customer_statement', %L)$q$, r ->> 'company', cc));
  return next is(e, want, 'sst_03: revoking as the cashier: the same answer');
  perform tests.as_postgres();
  return next is((select count(*)::int from private.share_links where document_type = 'customer_statement' and document_id = tests.tr_k(r, 'mainonly')), 0,
                 'sst_03: no link was made for the refused calls');
  return next ok(tests.sst_cerr(r, 'acc_u', tests.tr_k(r, 'mainonly')) is null, 'sst_03: ... while an accountant of every branch may share any customer');
end $$;

-- ------------------------------------------------------------------ sst_04 one token while nothing moves, a new one after a movement
create or replace function tests.test_sst_04_reuse_and_new()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst04@x.test'); cc uuid := tests.tr_k(r, 'cc'); t1 text; t2 text; t3 text; v1 jsonb;
begin
  perform tests.sst_sell(r, cc, 100);
  t1 := tests.sst_share(r, 'user', cc);
  t2 := tests.sst_share(r, 'user', cc);
  return next is(t2, t1, 'sst_04: a second call without a movement returns the same token');
  return next is((select count(*)::int from private.share_links where document_type = 'customer_statement' and document_id = cc), 1, 'sst_04: ... one row');
  v1 := tests.sst_view(t1);
  perform tests.sst_receipt(r, cc, 40);
  t3 := tests.sst_share(r, 'user', cc);
  return next isnt(t3, t1, 'sst_04: after a new receipt: a new token');
  return next is((tests.sst_view(t3) -> 'document' ->> 'closing_balance')::numeric, 60::numeric, 'sst_04: the new link shows 100 - 40 = 60');
  return next is(tests.sst_view(t1), v1, 'sst_04: the old link still shows what it showed');
  return next is((tests.sst_view(t1) -> 'document' ->> 'closing_balance')::numeric, 100::numeric, 'sst_04: ... its old balance, 100');
  return next is(tests.sst_share(r, 'user', cc), t3, 'sst_04: a third call matches the newest link');
  -- another member of every branch sees the same statement: the same link
  return next is(tests.sst_share(r, 'acc_u', cc), t3, 'sst_04: an accountant of every branch gets the same link');
end $$;

-- ------------------------------------------------------------------ sst_05 a payment after the link is made
create or replace function tests.test_sst_05_frozen_balance()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst05@x.test'); cc uuid := tests.tr_k(r, 'cc'); t text; v1 jsonb;
begin
  perform tests.sst_sell(r, cc, 100);
  t := tests.sst_share(r, 'user', cc);
  v1 := tests.sst_view(t);
  perform tests.sst_receipt(r, cc, 100);
  perform tests.sst_sell(r, cc, 30);
  return next is(tests.sst_view(t), v1, 'sst_05: after a payment and a new invoice the page is unchanged');
  return next is((tests.sst_view(t) -> 'document' ->> 'closing_balance')::numeric, 100::numeric, 'sst_05: ... the balance of the day it was made');
  return next is(v1 -> 'document' -> 'as_of', to_jsonb(tests.sst_today(r)), 'sst_05: as_of is the company''s date the link was made');
  return next is((tests.sst_stmt(r, 'user', cc) ->> 'closing_balance')::numeric, 30::numeric, 'sst_05: (the live statement has moved to 30)');
end $$;

-- ------------------------------------------------------------------ sst_06 a change of the company's profile after the link is made
create or replace function tests.test_sst_06_frozen_seller()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst06@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc'); t text; v_then jsonb;
begin
  perform tests.ssn_fill(r, tests.ssn_profile('11'));
  perform tests.sst_sell(r, cc, 100);
  v_then := tests.ssn_live(c);
  t := tests.sst_share(r, 'user', cc);
  return next is(tests.sst_view(t) -> 'company', v_then, 'sst_06: company: the profile of the day the link was made');
  perform tests.ssn_fill(r, tests.ssn_profile('22'));
  return next isnt(tests.ssn_live(c), v_then, 'sst_06: (the profile has changed)');
  return next is(tests.sst_view(t) -> 'company', v_then, 'sst_06: after the change the page still names the seller as he was');
  return next ok(strpos(tests.sst_view(t)::text, '30022') = 0, 'sst_06: ... the new tax number is nowhere on it');
end $$;

-- ------------------------------------------------------------------ sst_07 revoked, expired
create or replace function tests.test_sst_07_revoked_expired()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst07@x.test'); c uuid := tests.tr_k(r, 'company'); cc uuid := tests.tr_k(r, 'cc'); t text; t2 text;
begin
  perform tests.sst_sell(r, cc, 100);
  t := tests.sst_share(r, 'user', cc);
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next is(public.share_link_revoke(c, 'customer_statement', cc), '{"revoked":1}'::jsonb, 'sst_07: revoke ends the live link');
  perform tests.as_postgres();
  return next is(tests.sst_verr(t), jsonb_build_object('code', 'NOT_FOUND', 'detail', null), 'sst_07: a revoked statement link: NOT_FOUND');
  t2 := tests.sst_share(r, 'user', cc);
  return next isnt(t2, t, 'sst_07: the next call makes a new token');
  update private.share_links set expires_at = now() - interval '1 second' where token = t2;
  return next is(tests.sst_verr(t2), jsonb_build_object('code', 'NOT_FOUND', 'detail', null), 'sst_07: an expired statement link: NOT_FOUND');
  return next isnt(tests.sst_share(r, 'user', cc), t2, 'sst_07: after expiry the next call makes a new token');
end $$;

-- ------------------------------------------------------------------ sst_08 the whole account or nothing
create or replace function tests.test_sst_08_branch_scope()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst08@x.test'); cc uuid := tests.tr_k(r, 'cc'); v jsonb; s jsonb;
begin
  perform tests.sst_sell(r, cc, 250, 'wb');    -- branch B
  perform tests.sst_receipt(r, cc, 250);       -- main branch: the customer owes nothing
  return next is((tests.sst_stmt(r, 'bm_u', cc) ->> 'closing_balance')::numeric, 250::numeric,
                 'sst_08: (branch B''s manager alone would see 250 owed; the true balance is 0)');
  return next is(tests.sst_cerr(r, 'bm_u', cc), jsonb_build_object('code', 'NOT_FOUND', 'detail', null),
                 'sst_08: a branch-limited manager cannot make a statement link: NOT_FOUND');
  return next is((select count(*)::int from private.share_links where document_type = 'customer_statement' and document_id = cc), 0,
                 'sst_08: ... no row was written');
  return next is((select count(*)::int from private.rate_hits where key = 'u:' || (r ->> 'bm_u') || ':share_statement'), 0,
                 'sst_08: ... and no rate hit was kept');
  v := tests.sst_view(tests.sst_share(r, 'user', cc));
  s := tests.sst_stmt(r, 'user', cc);
  return next ok(v -> 'document' -> 'branch_scoped' = 'false'::jsonb and jsonb_array_length(v -> 'lines') = 2,
                 'sst_08: the owner''s statement: every branch, two lines');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, 0::numeric, 'sst_08: ... the true balance, 0');
  return next is((v -> 'document' ->> 'closing_balance')::numeric, (s ->> 'closing_balance')::numeric, 'sst_08: ... = customer_statement''s');
end $$;

-- ------------------------------------------------------------------ sst_09 the rate limit
create or replace function tests.test_sst_09_rate_limited()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst09@x.test'); cc uuid := tests.tr_k(r, 'cc'); i int; e jsonb; v_ok int := 0;
begin
  perform tests.sst_sell(r, cc, 100);
  for i in 1..30 loop
    if tests.sst_cerr(r, 'user', cc) is null then v_ok := v_ok + 1; end if;
  end loop;
  return next is(v_ok, 30, 'sst_09: 30 statement links in 10 minutes: allowed');
  e := tests.sst_cerr(r, 'user', cc);
  return next is(e ->> 'code', 'RATE_LIMITED', 'sst_09: the 31st: RATE_LIMITED');
  return next ok((e -> 'detail' ->> 'retry_after')::int between 1 and 600, 'sst_09: ... with retry_after');
  return next ok(tests.sst_cerr(r, 'acc_u', cc) is null, 'sst_09: another member is counted on his own');
  return next ok(tests.shr_cerr(r, 'user', 'sales_invoice', (select id from public.sales_invoices where company_id = tests.tr_k(r, 'company') limit 1)) is null,
                 'sst_09: an invoice link is not counted with statements');
end $$;

-- ------------------------------------------------------------------ sst_10 T7-A3b survives this migration (it redefines public_document_view
-- after 20270122000004): an individual's shared invoice still names his numbers (also share_identity sbi_02), his statement link names him only
create or replace function tests.test_sst_10_keeps_t7_a3b()
returns setof text language plpgsql as $$
declare r jsonb := tests.sst_new('sst10@x.test'); v_cust uuid; v_inv uuid; v jsonb;
begin
  v_cust := tests.psn_cust(r, 'علي التاجر', jsonb_build_object('customer_type', 'individual', 'tax_number', '300-222', 'commercial_registration', 'CR-88'));
  perform tests.as_postgres();
  v_inv := tests.sst_sell(r, v_cust, 100);
  v := tests.sst_view(tests.ssn_share(r, 'user', 'sales_invoice', v_inv));
  return next is(v -> 'customer', jsonb_build_object('name', 'علي التاجر', 'tax_number', '300-222', 'commercial_registration', 'CR-88',
                                                      'phone', '0912345678', 'address', 'الخرطوم بحري'),
                 'sst_10: an individual''s shared invoice still names his tax number and registration (T7-A3b), and his contact (T8-4)');
  v := tests.sst_view(tests.sst_share(r, 'user', v_cust));
  return next is(v -> 'customer', jsonb_build_object('name', 'علي التاجر'), 'sst_10: his statement link names him only: {name}');
  return next ok(strpos(v::text, '300-222') = 0 and strpos(v::text, 'CR-88') = 0, 'sst_10: ... his numbers are nowhere on the statement');
end $$;
