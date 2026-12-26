-- T002 Task 5: cash boxes and bank accounts, vouchers (receipt / payment / expense / transfer) and exchange-difference
-- settlement (private.allocate_settlement).
-- Uses tests.acc_new_company / tests.acc_id / tests.acc_err (accounts.test.sql), tests.jv_* (journals.test.sql) and
-- tests.fp_period (periods.test.sql); all helper functions are created before any test runs.
-- The settlement tests register a fake document table (tests.fake_docs) in private.settlement_sources: T004 / T005
-- register their invoice tables the same way.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- company with a USD rate of 2500; claims = the owner. {user, company, branch, box (cash_accounts id), acc (1111)}
create or replace function tests.vc_new(p_email text, p_rate numeric default 2500)
returns jsonb language plpgsql as $$
declare r jsonb := tests.acc_new_company(p_email); v_c uuid := (r ->> 'company')::uuid;
begin
  if p_rate is not null then
    perform public.exchange_rate_set(v_c, 'USD', p_rate);
  end if;
  return r || jsonb_build_object('box', (select id from public.cash_accounts where company_id = v_c and branch_id = (r ->> 'branch')::uuid),
                                 'acc', tests.acc_id(v_c, 'cash'));
end $$;

create or replace function tests.vc_acc(p_company uuid, p_code text)
returns uuid language sql as $$ select id from public.accounts where company_id = p_company and code = p_code $$;

-- saves a draft, returns its id
create or replace function tests.vc_save(p_company uuid, p_voucher jsonb)
returns uuid language sql as $$ select (public.voucher_save_draft(p_company, p_voucher) ->> 'id')::uuid $$;

-- saves and posts, returns the voucher id
create or replace function tests.vc_post(p_company uuid, p_voucher jsonb)
returns uuid language plpgsql as $$
declare v_id uuid := tests.vc_save(p_company, p_voucher);
begin
  perform public.voucher_post(p_company, v_id);
  return v_id;
end $$;

-- T014-3: a voucher that pays a supplier above what he is owed, with the yes (cash_checked_post carries it; the box may go below zero)
create or replace function tests.vc_post_yes(p_company uuid, p_voucher uuid, p_surplus numeric)
returns jsonb language sql as $$
  select public.cash_checked_post(p_company, 'voucher_post', jsonb_build_object('voucher_id', p_voucher, 'confirm_surplus', p_surplus),
           jsonb_build_object('confirm_negative_cash', true, 'accounts', (select jsonb_agg(jsonb_build_object('cash_account_id', v.cash_account_id, 'balance_after', -999999999999))
                                                                            from public.vouchers v where v.id = p_voucher))) $$;

-- a plain SDG expense payload
create or replace function tests.vc_expense(p_box uuid, p_category uuid, p_amount numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('type', 'expense', 'cash_account_id', p_box, 'category_account_id', p_category,
                            'amount', p_amount, 'note', 'اختبار') || coalesce(p_extra, '{}'::jsonb) $$;

-- the posted lines of a voucher: [code|key:side:amount:branch-code ...] sorted
create or replace function tests.vc_lines(p_voucher uuid)
returns text language sql stable as $$
  select coalesce(string_agg(a.code || ':' || case when l.debit > 0 then 'D' else 'C' end || ':'
                             || trim(trailing '.' from trim(trailing '0' from (l.debit + l.credit)::text)),
                             ' ' order by l.line_no), '')
    from public.vouchers v
    join public.journal_lines l on l.company_id = v.company_id and l.entry_id = v.journal_entry_id
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where v.id = p_voucher $$;

-- registers the fake document table for customers and suppliers (contract: id, company_id, party_id, currency,
-- exchange_rate, total, is_open)
create or replace function tests.vc_fake_docs()
returns void language plpgsql as $$
begin
  create table if not exists tests.fake_docs (
    id uuid primary key default gen_random_uuid(), company_id uuid not null, party_id uuid not null,
    currency text not null, exchange_rate numeric not null, total numeric not null, is_open boolean not null default true);
  insert into private.settlement_sources (document_type, relation, party_type)
  values ('test_sales_doc', 'tests.fake_docs'::regclass, 'customer'), ('test_purchase_doc', 'tests.fake_docs'::regclass, 'supplier')
  on conflict (document_type) do update set relation = excluded.relation, party_type = excluded.party_type;
end $$;

-- a fake document, no postings
create or replace function tests.vc_doc(p_company uuid, p_party uuid, p_currency text, p_rate numeric, p_total numeric default 1000000)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into tests.fake_docs (company_id, party_id, currency, exchange_rate, total) values (p_company, p_party, p_currency, p_rate, p_total) returning id into v_id;
  return v_id;
end $$;

-- a fake invoice WITH its original posting (so the party account has something to clear):
-- sales: Dr ar (party, amount in the document currency at the document rate) / Cr sales; purchase: Dr inventory / Cr ap.
create or replace function tests.vc_inv(p_company uuid, p_party uuid, p_kind text, p_currency text, p_rate numeric, p_amount numeric)
returns uuid language plpgsql as $$
declare v_id uuid := tests.vc_doc(p_company, p_party, p_currency, p_rate, p_amount); v_base numeric := round(p_amount * p_rate, 2);
begin
  if p_kind = 'sales' then
    perform tests.jv_post(p_company, jsonb_build_array(
      jsonb_build_object('account_key', 'ar', 'debit', p_amount, 'currency', p_currency, 'exchange_rate', p_rate, 'party_type', 'customer', 'party_id', p_party),
      jsonb_build_object('account_key', 'sales', 'credit', v_base)));
  else
    perform tests.jv_post(p_company, jsonb_build_array(
      jsonb_build_object('account_key', 'inventory', 'debit', v_base),
      jsonb_build_object('account_key', 'ap', 'credit', p_amount, 'currency', p_currency, 'exchange_rate', p_rate, 'party_type', 'supplier', 'party_id', p_party)));
  end if;
  return v_id;
end $$;

-- a party's balance on a control account: base (debit - credit) and USD amount_currency (debit - credit, USD lines only)
create or replace function tests.vc_pbase(p_company uuid, p_key text, p_party uuid)
returns numeric language sql stable as $$
  select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l
   where l.company_id = p_company and l.account_id = tests.acc_id(p_company, p_key) and l.party_id = p_party $$;
create or replace function tests.vc_pusd(p_company uuid, p_key text, p_party uuid)
returns numeric language sql stable as $$
  select coalesce(sum(case when l.debit > 0 then l.amount_currency else -l.amount_currency end), 0) from public.journal_lines l
   where l.company_id = p_company and l.account_id = tests.acc_id(p_company, p_key) and l.party_id = p_party and l.currency = 'USD' $$;

-- ------------------------------------------------------------------ onboarding: the main cash box and the USD rate
create or replace function tests.test_vouchers_01_onboarding()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('vc1@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_u uuid; v_c2 uuid; ca public.cash_accounts;
begin
  select * into ca from public.cash_accounts where company_id = v_c;
  return next is((select count(*)::int from public.cash_accounts where company_id = v_c), 1, 'one cash box after onboarding');
  return next is(ca.account_id, tests.acc_id(v_c, 'cash'), 'the main branch box is the existing 1111 (cash key)');
  return next is((select code from public.accounts where id = ca.account_id), '1111', 'account 1111');
  return next is(ca.branch_id, v_b, 'on the main branch');
  return next is(ca.kind, 'cash', 'kind cash');
  return next is(ca.currency, 'SDG', 'currency SDG');
  return next is(ca.is_active, true, 'active');
  return next is(ca.name, (select name_ar from public.accounts where id = ca.account_id), 'named like the account');
  return next is((select count(*)::int from public.accounts where company_id = v_c), 124, 'still 124 accounts (1111 reused)');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c), 26, 'still the 26 company-level mappings');
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c), 0, 'no usd_rate in the payload => no rate row');

  v_u := tests.create_user('vc1b@x.test');
  perform tests.set_claims(v_u);
  v_c2 := (public.onboarding_create_company(jsonb_build_object('request_id', gen_random_uuid(), 'name', 'شركة', 'branch_name', 'الرئيسي',
            'usd_rate', 2650.25)) ->> 'company_id')::uuid;
  return next is((select count(*)::int from public.exchange_rates where company_id = v_c2), 1, 'usd_rate => one exchange_rates row');
  return next is((select rate from public.exchange_rates where company_id = v_c2), 2650.25::numeric, 'the rate');
  return next is((select currency from public.exchange_rates where company_id = v_c2), 'USD', 'USD');
  return next ok((select effective_at <= clock_timestamp() and effective_at > now() - interval '1 minute' from public.exchange_rates where company_id = v_c2),
    'effective now');
  return next is(private.current_rate(v_c2, 'USD', clock_timestamp()), 2650.25::numeric, 'current_rate finds it');
  return next is((select count(*)::int from public.cash_accounts where company_id = v_c2), 1, 'second company has its own box');
end $$;

-- ------------------------------------------------------------------ branch_upsert: a box per branch (amendment B)
create or replace function tests.test_vouchers_02_branch_cash_box()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('vc2@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_b2 uuid; v_b3 uuid; ca public.cash_accounts; a public.accounts;
begin
  v_b2 := (public.branch_upsert(v_c, '{"code":"B2","name_ar":"فرع أم درمان","name_en":"Omdurman"}'::jsonb) ->> 'id')::uuid;
  select * into ca from public.cash_accounts where company_id = v_c and branch_id = v_b2;
  select * into a from public.accounts where id = ca.account_id;
  return next is((select count(*)::int from public.cash_accounts where company_id = v_c), 2, 'a new branch gets a cash box');
  return next is(a.code, '1113', 'next free code under 111 (1112 is petty cash)');
  return next is(a.name_ar, 'خزينة فرع أم درمان', 'Arabic name: خزينة <branch>');
  return next is(a.name_en, 'Cash Box – Omdurman', 'English name');
  return next is(a.type, 'asset', 'asset');
  return next is(a.normal_balance, 'debit', 'debit normal');
  return next is(a.is_group, false, 'a leaf');
  return next is(a.currency, 'SDG', 'SDG');
  return next is(a.system_key, null, 'not a system account');
  return next is((select code from public.accounts where id = a.parent_id), '111', 'under group 111');
  return next is(ca.kind, 'cash', 'kind cash');
  return next is(ca.currency, 'SDG', 'box currency SDG');
  return next is(ca.name, 'خزينة فرع أم درمان', 'box name');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c and branch_id = v_b2 and key = 'cash' and account_id = a.id), 1,
    'a branch-level cash mapping to the box');
  return next is(private.mapped_account(v_c, v_b2, 'cash'), a.id, 'mapped_account(branch, cash) = the branch box');
  return next is(private.mapped_account(v_c, v_main, 'cash'), tests.acc_id(v_c, 'cash'), 'the main branch still maps to 1111');
  return next is((select count(*)::int from public.accounts where company_id = v_c), 125, 'one new account');

  v_b3 := (public.branch_upsert(v_c, '{"code":"B3","name_ar":"فرع بحري"}'::jsonb) ->> 'id')::uuid;
  return next is((select a2.code from public.cash_accounts c2 join public.accounts a2 on a2.id = c2.account_id where c2.branch_id = v_b3), '1114',
    'the next branch gets 1114');
  return next is((select a2.name_en from public.cash_accounts c2 join public.accounts a2 on a2.id = c2.account_id where c2.branch_id = v_b3),
    'Cash Box – فرع بحري', 'no English name => the Arabic one in the English title');

  -- an update does not create another box
  perform public.branch_upsert(v_c, jsonb_build_object('id', v_b3, 'name_ar', 'بحري 2'));
  return next is((select count(*)::int from public.cash_accounts where company_id = v_c and branch_id = v_b3), 1, 'updating a branch creates no box');
  -- audit: the new account is audited like account_upsert's
  return next ok((select count(*) from audit.log where company_id = v_c and table_name = 'accounts' and action = 'insert' and record_id = a.id) = 1,
    'the account insert is audited');
  return next ok((select count(*) from audit.log where company_id = v_c and table_name = 'cash_accounts' and record_id = ca.id) >= 1,
    'the cash box insert is audited');
end $$;

-- ------------------------------------------------------------------ cash_account_upsert, overflow groups
create or replace function tests.test_vouchers_03_cash_account_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('vc3@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_usd jsonb; v_bank jsonb; v_id uuid; v_i int; v_last jsonb; v_a public.accounts; v_g public.accounts;
begin
  v_usd := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'خزينة الدولار', 'name_en', 'USD Cash'));
  select * into v_a from public.accounts where id = (v_usd ->> 'account_id')::uuid;
  return next is(v_a.code, '1113', 'USD box: 1113');
  return next is(v_a.currency, 'USD', 'USD account currency');
  return next is(v_a.name_ar, 'خزينة الدولار', 'account name = box name');
  return next is(v_a.name_en, 'USD Cash', 'English name');
  return next is((select currency from public.cash_accounts where id = (v_usd ->> 'id')::uuid), 'USD', 'box currency USD');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c and branch_id is not null), 0,
    'no mapping for an RPC-created box');

  v_bank := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'bank', 'branch_id', v_main, 'name', 'بنك الخرطوم'));
  select * into v_a from public.accounts where id = (v_bank ->> 'account_id')::uuid;
  return next is(v_a.code, '1123', 'bank: next free code under 112 (1121, 1122 are taken)');
  return next is((select code from public.accounts where id = v_a.parent_id), '112', 'under group 112');
  return next is((select kind from public.cash_accounts where id = (v_bank ->> 'id')::uuid), 'bank', 'kind bank');
  return next is(v_a.currency, 'SDG', 'currency defaults to SDG');

  -- rename
  perform public.cash_account_upsert(v_c, jsonb_build_object('id', v_bank ->> 'id', 'name', 'بنك الخرطوم - الرئيسي', 'name_en', 'Bank of Khartoum'));
  return next is((select name from public.cash_accounts where id = (v_bank ->> 'id')::uuid), 'بنك الخرطوم - الرئيسي', 'renamed box');
  return next is((select name_ar from public.accounts where id = (v_bank ->> 'account_id')::uuid), 'بنك الخرطوم - الرئيسي', 'renamed account');
  return next is((select name_en from public.accounts where id = (v_bank ->> 'account_id')::uuid), 'Bank of Khartoum', 'renamed account (English)');
  return next is(tests.acc_err(format($q$select public.cash_account_upsert(%L, jsonb_build_object('id', %L, 'currency', 'USD'))$q$, v_c, v_bank ->> 'id')),
    '[{"field":"currency","code":"immutable"}]'::jsonb, 'currency cannot change');
  return next is(tests.acc_err(format($q$select public.cash_account_upsert(%L, jsonb_build_object('id', %L, 'kind', 'cash'))$q$, v_c, v_bank ->> 'id')),
    '[{"field":"kind","code":"immutable"}]'::jsonb, 'kind cannot change');

  -- validation
  return next ok(tests.acc_err(format($q$select public.cash_account_upsert(%L, '{"kind":"safe","branch_id":"%s","name":"x"}'::jsonb)$q$, v_c, v_main)) @> '[{"field":"kind","code":"invalid"}]',
    'bad kind');
  return next ok(tests.acc_err(format($q$select public.cash_account_upsert(%L, '{"kind":"cash","branch_id":"%s","name":"x","currency":"EUR"}'::jsonb)$q$, v_c, v_main)) @> '[{"field":"currency","code":"invalid"}]',
    'bad currency');
  return next ok(tests.acc_err(format($q$select public.cash_account_upsert(%L, '{"kind":"cash","branch_id":"%s","name":"  "}'::jsonb)$q$, v_c, v_main)) @> '[{"field":"name","code":"invalid"}]',
    'blank name');
  return next ok(tests.acc_err(format($q$select public.cash_account_upsert(%L, '{"kind":"cash","branch_id":"%s","name":"x"}'::jsonb)$q$, v_c, gen_random_uuid())) @> '[{"field":"branch_id","code":"not_found"}]',
    'unknown branch');
  return next ok(tests.acc_err(format($q$select public.cash_account_upsert(%L, '{"kind":"cash","name":"x"}'::jsonb)$q$, v_c)) @> '[{"field":"branch_id","code":"invalid"}]',
    'missing branch');
  return next throws_ok(format($q$select public.cash_account_upsert(%L, jsonb_build_object('id', %L, 'name', 'x'))$q$, v_c, gen_random_uuid()),
    'P0001', 'NOT_FOUND', 'unknown id');

  -- 111 has 1111, 1112, 1113 (USD); fill 1114..1119, the next box opens the overflow group
  for v_i in 1..6 loop
    v_last := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'name', 'صندوق ' || v_i));
  end loop;
  return next is((select code from public.accounts where id = (v_last ->> 'account_id')::uuid), '1119', 'group 111 filled up to 1119');
  v_last := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'name', 'صندوق إضافي'));
  select * into v_a from public.accounts where id = (v_last ->> 'account_id')::uuid;
  select * into v_g from public.accounts where id = v_a.parent_id;
  return next is(v_a.code, '1161', 'first box of the overflow group: 1161');
  return next is(v_g.code, '116', 'the next free 3-digit group under 11 (111..115 are taken)');
  return next is(v_g.name_ar, 'خزائن الفروع', 'overflow group name (Arabic)');
  return next is(v_g.name_en, 'Branch Cash Boxes', 'overflow group name (English)');
  return next is(v_g.is_group, true, 'a group');
  return next is((select code from public.accounts where id = v_g.parent_id), '11', 'under 11');
  return next is(v_g.type, 'asset', 'asset group');
  v_last := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'name', 'صندوق إضافي 2'));
  return next is((select code from public.accounts where id = (v_last ->> 'account_id')::uuid), '1162', 'the second continues in the same group');
  return next is((select count(*)::int from public.accounts where company_id = v_c and code = '116'), 1, 'one overflow group');
  -- the code = level rule holds for everything created
  return next is((select count(*)::int from public.accounts a join public.accounts p on p.id = a.parent_id
                   where a.company_id = v_c and (char_length(a.code) <> char_length(p.code) + 1 or left(a.code, char_length(p.code)) <> p.code)), 0,
    'code = level everywhere');
end $$;

-- ------------------------------------------------------------------ cash_account_upsert: permission, scope, deactivation
create or replace function tests.test_vouchers_04_cash_account_authorization_and_deactivation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc4@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_mgr uuid := tests.create_user('vc4m@x.test'); v_acct uuid := tests.create_user('vc4a@x.test');
  v_b2 uuid; v_new jsonb; v_cat uuid := tests.vc_acc((r ->> 'company')::uuid, '5222'); v_v uuid; v_detail text;
begin
  v_b2 := tests.jv_branch(v_c, 'B2');
  perform tests.add_member(v_c, v_mgr, 'branch_manager', array['MAIN']);
  perform tests.add_member(v_c, v_acct, 'accountant', array['MAIN']);

  perform tests.set_claims(v_mgr);
  return next throws_ok(format($q$select public.cash_account_upsert(%L, jsonb_build_object('kind', 'cash', 'branch_id', %L, 'name', 'x'))$q$, v_c, v_main),
    'P0001', 'INSUFFICIENT_PERMISSION', 'a branch manager cannot manage cash accounts');
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.cash_account_upsert(%L, jsonb_build_object('kind', 'cash', 'branch_id', %L, 'name', 'x'))$q$, v_c, v_b2),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'an accountant scoped to MAIN cannot create a box on another branch');
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.set_claims(tests.create_user('vc4x@x.test'));
  return next throws_ok(format($q$select public.cash_account_upsert(%L, jsonb_build_object('kind', 'cash', 'branch_id', %L, 'name', 'x'))$q$, v_c, v_main),
    'P0001', 'NOT_A_MEMBER', 'a stranger is not a member');
  perform tests.set_claims((r ->> 'user')::uuid);

  -- an inactive branch takes no new box
  perform tests.jv_branch(v_c, 'B3', false);
  return next ok(tests.acc_err(format($q$select public.cash_account_upsert(%L, jsonb_build_object('kind', 'cash', 'branch_id', %L, 'name', 'x'))$q$, v_c,
                  tests.branch_id(v_c, 'B3'))) @> '[{"field":"branch_id","code":"inactive"}]', 'inactive branch');

  -- deactivation: only with a zero balance
  v_new := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'name', 'صندوق مؤقت'));
  v_v := tests.vc_post(v_c, tests.vc_expense(v_box, v_cat, 10));  -- unrelated box: 1111
  perform tests.jv_post(v_c, jsonb_build_array(
    tests.jv_line((v_new ->> 'account_id')::uuid, 'debit', 500), tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 500)));
  begin
    perform public.cash_account_upsert(v_c, jsonb_build_object('id', v_new ->> 'id', 'is_active', false));
    return next fail('a box with a balance must not deactivate');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'IN_USE', 'balance <> 0 => IN_USE');
    return next is(v_detail::jsonb ->> 'reason', 'balance', 'reason balance');
  end;
  return next is((select is_active from public.cash_accounts where id = (v_new ->> 'id')::uuid), true, 'still active');
  perform tests.jv_post(v_c, jsonb_build_array(
    tests.jv_line((v_new ->> 'account_id')::uuid, 'credit', 500), tests.jv_line(tests.acc_id(v_c, 'sales'), 'debit', 500)));
  perform public.cash_account_upsert(v_c, jsonb_build_object('id', v_new ->> 'id', 'is_active', false));
  return next is((select is_active from public.cash_accounts where id = (v_new ->> 'id')::uuid), false, 'zero balance => deactivated');
  -- a USD box nets to zero in SDG but not in dollars: refused
  v_new := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'دولار'));
  perform tests.jv_post(v_c, jsonb_build_array(
    tests.jv_line((v_new ->> 'account_id')::uuid, 'debit', 10, '{"currency":"USD","exchange_rate":2500}'),
    tests.jv_line(tests.acc_id(v_c, 'sales'), 'credit', 25000)));
  perform tests.jv_post(v_c, jsonb_build_array(
    tests.jv_line((v_new ->> 'account_id')::uuid, 'credit', 5, '{"currency":"USD","exchange_rate":5000}'),
    tests.jv_line(tests.acc_id(v_c, 'sales'), 'debit', 25000)));
  return next throws_ok(format($q$select public.cash_account_upsert(%L, jsonb_build_object('id', %L, 'is_active', false))$q$, v_c, v_new ->> 'id'),
    'P0001', 'IN_USE', 'SDG nets to zero but 5 USD remain => IN_USE');
  -- an inactive box takes no voucher
  perform public.cash_account_upsert(v_c, jsonb_build_object('id', (select id from public.cash_accounts where branch_id = v_main and account_id = tests.vc_acc(v_c, '1113')) , 'is_active', false));
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense((select id from public.cash_accounts where account_id = tests.vc_acc(v_c, '1113')), v_cat, 5))) @> '[{"field":"cash_account_id","code":"inactive"}]',
    'a voucher on an inactive box => cash_account_id/inactive');
end $$;

-- ------------------------------------------------------------------ the brief: an electricity expense, 50,000 from the branch box
create or replace function tests.test_vouchers_05_expense_electricity()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc5@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_elec uuid := tests.vc_acc((r ->> 'company')::uuid, '5222'); v_id uuid; v_res jsonb; v_je public.journal_entries; v_d jsonb; vv public.vouchers;
begin
  v_d := public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 50000, '{"reference":"فاتورة 123"}'));
  v_id := (v_d ->> 'id')::uuid;
  select * into vv from public.vouchers where id = v_id;
  return next is(v_d ->> 'status', 'draft', 'save_draft returns status draft');
  return next is(vv.status, 'draft', 'draft row');
  return next is(vv.number, null, 'a draft has no number');
  return next is(vv.type, 'expense', 'type');
  return next is(vv.branch_id, v_main, 'the voucher belongs to the cash box branch');
  return next is(vv.currency, 'SDG', 'currency of the box');
  return next is(vv.exchange_rate, 1::numeric, 'SDG rate 1');
  return next is(vv.amount, 50000::numeric, 'amount');
  return next is(vv.counter_account_id, v_elec, 'the category is stored as the counter account');
  return next is(vv.notes, 'اختبار', 'note => notes');
  return next is(vv.reference, 'فاتورة 123', 'reference');
  return next is(vv.voucher_date, tests.jv_today(), 'date defaults to today (company time zone)');
  return next is((select count(*)::int from public.journal_entries where company_id = v_c), 0, 'a draft posts nothing');

  v_res := public.voucher_post(v_c, v_id);
  select * into vv from public.vouchers where id = v_id;
  select * into v_je from public.journal_entries where id = vv.journal_entry_id;
  return next is(v_res ->> 'number', 'EXP-MAIN-000001', 'EXP numbering from the T001 sequence');
  return next is(v_res ->> 'status', 'posted', 'result status');
  return next is((v_res ->> 'id')::uuid, v_id, 'result id');
  return next is(jsonb_typeof(v_res -> 'warnings'), 'array', 'result carries warnings');
  return next is(vv.status, 'posted', 'posted');
  return next is(vv.number, 'EXP-MAIN-000001', 'number stored');
  return next is(vv.amount_base, 50000::numeric, 'amount_base');
  return next ok(vv.posted_at is not null and vv.posted_by = (r ->> 'user')::uuid, 'posted_at / posted_by');
  return next is(v_je.source_type, 'voucher', 'journal source_type voucher');
  return next is(v_je.source_id, v_id, 'journal source_id = voucher id');
  return next is(v_je.status, 'posted', 'entry posted');
  return next is(v_je.branch_id, v_main, 'entry branch');
  return next is(v_je.entry_date, vv.voucher_date, 'entry date = voucher date');
  return next is(tests.vc_lines(v_id), '5222:D:50000 1111:C:50000', 'expense debit / cash credit');
  return next is(tests.jv_bal(v_c, v_elec), 50000::numeric, 'the expense account is debited');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), -50000::numeric, 'the cash box is credited');
  return next is((select count(*)::int from public.journal_lines where entry_id = vv.journal_entry_id and branch_id = v_main), 2, 'both lines carry the branch');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'post' and table_name = 'vouchers' and record_id = v_id
                     and document_number = 'EXP-MAIN-000001'), 1, 'semantic audit event post on the voucher');
  return next is((select count(*)::int from public.voucher_allocations where voucher_id = v_id), 0, 'no allocations');

  -- a second expense: sequential number
  v_id := tests.vc_post(v_c, tests.vc_expense(v_box, v_elec, 1));
  return next is((select number from public.vouchers where id = v_id), 'EXP-MAIN-000002', 'numbers are sequential');
end $$;

-- ------------------------------------------------------------------ expense validation (amendment G)
create or replace function tests.test_vouchers_06_expense_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc6@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_other jsonb := tests.vc_new('vc6o@x.test'); v_oc uuid := (v_other ->> 'company')::uuid;
  v_elec uuid; v_inactive uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_elec := tests.vc_acc(v_c, '5222');
  -- an inactive leaf expense account
  v_inactive := tests.vc_acc(v_c, '5229');
  update public.accounts set is_active = false where id = v_inactive;

  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, tests.vc_acc(v_c, '522'), 10)))
                 @> '[{"field":"category_account_id","code":"group"}]', 'a group account is no category');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, tests.vc_acc(v_c, '4111'), 10)))
                 @> '[{"field":"category_account_id","code":"not_expense"}]', 'a revenue account is no category');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, tests.vc_acc(v_c, '1112'), 10)))
                 @> '[{"field":"category_account_id","code":"not_expense"}]', 'an asset account is no category');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_inactive, 10)))
                 @> '[{"field":"category_account_id","code":"inactive"}]', 'an inactive account is no category');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, tests.vc_acc(v_oc, '5222'), 10)))
                 @> '[{"field":"category_account_id","code":"not_found"}]', 'another company''s account => not_found');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, null, 10) - 'category_account_id'))
                 @> '[{"field":"category_account_id","code":"required"}]', 'category required');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense((v_other ->> 'box')::uuid, v_elec, 10)))
                 @> '[{"field":"cash_account_id","code":"not_found"}]', 'another company''s box => not_found');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 10) - 'cash_account_id'))
                 @> '[{"field":"cash_account_id","code":"required"}]', 'box required');

  -- amounts
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 0)))
                 @> '[{"field":"amount","code":"invalid"}]', 'amount 0');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, -5)))
                 @> '[{"field":"amount","code":"invalid"}]', 'amount negative');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 10.005)))
                 @> '[{"field":"amount","code":"invalid"}]', 'SDG amount with 3 decimals');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 1) || '{"amount":"100"}'))
                 @> '[{"field":"amount","code":"invalid"}]', 'amount as a string');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 1) - 'amount'))
                 @> '[{"field":"amount","code":"required"}]', 'amount required');
  return next lives_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 10.5)), 'SDG amount with 1 decimal is fine');

  -- type, date, shape
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 5) || '{"type":"refund"}'))
                 @> '[{"field":"type","code":"invalid"}]', 'bad type');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 5) || '{"voucher_date":"31/12/2026"}'))
                 @> '[{"field":"voucher_date","code":"invalid"}]', 'bad date');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 5) || jsonb_build_object('party_type', 'customer', 'party_id', gen_random_uuid())))
                 @> '[{"field":"party","code":"not_allowed"}]', 'an expense has no party');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 5) || '{"notes":"%s"}'::jsonb || jsonb_build_object('reference', repeat('x', 121))))
                 @> '[{"field":"reference","code":"invalid"}]', 'reference too long');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, '[]'::jsonb)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'payload not an object');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, null)$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'null payload');
  return next is((select count(*)::int from public.vouchers where company_id = v_c), 1, 'only the valid draft was stored');
end $$;

-- ------------------------------------------------------------------ branch scope (the brief) and permissions
create or replace function tests.test_vouchers_07_scope_and_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc7@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_owner uuid := (r ->> 'user')::uuid; v_mgr uuid := tests.create_user('vc7m@x.test'); v_mgr2 uuid := tests.create_user('vc7m2@x.test');
  v_cash uuid := tests.create_user('vc7c@x.test');
  v_b2 uuid; v_box2 uuid; v_elec uuid := tests.vc_acc((r ->> 'company')::uuid, '5222'); v_id uuid; v_id2 uuid;
begin
  v_b2 := (public.branch_upsert(v_c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  select id into v_box2 from public.cash_accounts where company_id = v_c and branch_id = v_b2;
  perform tests.add_member(v_c, v_mgr, 'branch_manager', array['MAIN']);
  perform tests.add_member(v_c, v_mgr2, 'branch_manager', array['B2']);
  perform tests.add_member(v_c, v_cash, 'cashier', array['MAIN']);
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 100));   -- owner's draft on MAIN
  v_id2 := tests.vc_save(v_c, tests.vc_expense(v_box2, v_elec, 100));  -- owner's draft on B2

  perform tests.set_claims(v_mgr);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box2, v_elec, 50000)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'a branch manager spending from another branch''s box => BRANCH_OUT_OF_SCOPE (the brief)');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id2), 'P0001', 'BRANCH_OUT_OF_SCOPE', 'posting another branch''s draft');
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, 'x')$q$, v_c, v_id2), 'P0001', 'BRANCH_OUT_OF_SCOPE', 'cancelling another branch''s voucher');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 5) || jsonb_build_object('id', v_id2)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'editing another branch''s draft');
  -- the manager's own branch works, and the post is the manager's
  return next lives_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id), 'a branch manager posts an expense of his branch');
  return next is((select posted_by from public.vouchers where id = v_id), v_mgr, 'posted_by is the manager');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('type', 'payment', 'cash_account_id', v_box, 'counter_account_id', v_elec, 'amount', 5)),
    'P0001', 'INSUFFICIENT_PERMISSION', 'a branch manager has no cash.vouchers.post (only expenses)');
  return next lives_ok(format($q$select public.voucher_cancel(%L, %L, 'خطأ')$q$, v_c, v_id), 'a branch manager cancels his branch''s expense');
  -- visibility follows the branch
  return next is((select count(*)::int from public.cash_accounts where company_id = v_c), 2, 'owner sees both boxes');
  perform tests.set_claims(v_owner);
  perform tests.as_user(v_mgr2);
  return next is((select count(*)::int from public.vouchers where company_id = v_c), 1, 'a B2 manager sees only the B2 voucher (RLS)');
  return next is((select count(*)::int from public.cash_accounts where company_id = v_c), 1, 'a B2 manager sees only the B2 box (RLS)');
  perform tests.as_postgres();

  -- a cashier has neither permission
  perform tests.set_claims(v_cash);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 5)), 'P0001', 'INSUFFICIENT_PERMISSION', 'cashier: expense');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id2), 'P0001', 'INSUFFICIENT_PERMISSION', 'cashier: post');
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, 'x')$q$, v_c, v_id2), 'P0001', 'INSUFFICIENT_PERMISSION', 'cashier: cancel');
  -- a stranger
  perform tests.set_claims(tests.create_user('vc7x@x.test'));
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id2), 'P0001', 'NOT_A_MEMBER', 'stranger: post');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id2), 'P0001', 'NOT_AUTHENTICATED', 'anonymous: post');
  perform tests.set_claims(v_owner);
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, gen_random_uuid()), 'P0001', 'NOT_FOUND', 'unknown voucher');
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, 'x')$q$, v_c, gen_random_uuid()), 'P0001', 'NOT_FOUND', 'unknown voucher (cancel)');
  -- another company's voucher is not found through this company
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, (tests.vc_new('vc7o@x.test') ->> 'company')::uuid, v_id2), 'P0001', 'NOT_FOUND',
    'a voucher of another company');
end $$;

-- ------------------------------------------------------------------ receipts and payments without a party
create or replace function tests.test_vouchers_08_receipt_payment_numbers_and_state()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc8@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_misc uuid := tests.vc_acc((r ->> 'company')::uuid, '4213'); v_rent uuid := tests.vc_acc((r ->> 'company')::uuid, '5221');
  v_rc uuid; v_pay uuid; v_rc2 uuid; v_detail text;
begin
  v_rc := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 1500.5, 'reference', 'BNK-77'));
  v_pay := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_box, 'counter_account_id', v_rent, 'amount', 300));
  v_rc2 := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 10));
  return next is((select number from public.vouchers where id = v_rc), 'RCV-MAIN-000001', 'receipt number RCV');
  return next is((select number from public.vouchers where id = v_pay), 'PAY-MAIN-000001', 'payment number PAY');
  return next is((select number from public.vouchers where id = v_rc2), 'RCV-MAIN-000002', 'receipts count on their own sequence');
  return next is(tests.vc_lines(v_rc), '1111:D:1500.5 4213:C:1500.5', 'receipt: cash debit / counter credit');
  return next is(tests.vc_lines(v_pay), '5221:D:300 1111:C:300', 'payment: counter debit / cash credit');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), 1500.5 - 300 + 10, 'cash balance');
  return next is((select reference from public.vouchers where id = v_rc), 'BNK-77', 'reference kept');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'amount', 5))) @> '[{"field":"counter_account_id","code":"required"}]',
    'receipt without party or counter account');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 5,
                                     'party_type', 'customer', 'party_id', gen_random_uuid()))) @> '[{"field":"counter_account_id","code":"conflict"}]',
    'party and counter account are exclusive');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', tests.vc_acc(v_c, '1111'), 'amount', 5))) @> '[{"field":"counter_account_id","code":"not_allowed"}]',
    'the counter account is not a box (the box itself here)');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', tests.vc_acc(v_c, '3213'), 'amount', 5))) @> '[{"field":"counter_account_id","code":"not_allowed"}]',
    '3213 is a system account');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', tests.vc_acc(v_c, '411'), 'amount', 5))) @> '[{"field":"counter_account_id","code":"group"}]',
    'a group is no counter account');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'vendor', 'party_id', gen_random_uuid(), 'amount', 5))) @> '[{"field":"party","code":"invalid"}]',
    'bad party type');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'party_type', 'customer', 'amount', 5))) @> '[{"field":"party","code":"invalid"}]',
    'party type without id');

  -- state machine: draft -> posted -> cancelled
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_rc), 'P0001', 'DOCUMENT_NOT_DRAFT', 'posting a posted voucher => DOCUMENT_NOT_DRAFT');
  begin
    perform public.voucher_post(v_c, v_rc);
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(v_detail::jsonb ->> 'status', 'posted', 'detail carries the status');
  end;
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, tests.vc_acc(v_c, '5222'), 5) || jsonb_build_object('id', v_rc, 'type', 'receipt')),
    'P0001', 'DOCUMENT_NOT_DRAFT', 'a posted voucher cannot be edited');
  return next throws_ok(format($q$update public.vouchers set amount = 1 where id = %L$q$, v_rc), 'P0001', 'DOCUMENT_NOT_DRAFT', 'the guard: a posted voucher is immutable');
  return next throws_ok(format($q$update public.vouchers set notes = 'x' where id = %L$q$, v_rc), 'P0001', 'DOCUMENT_NOT_DRAFT', 'the guard: any column');
  return next throws_ok(format($q$delete from public.vouchers where id = %L$q$, v_rc), 'P0001', 'DOCUMENT_NOT_DRAFT', 'the guard: no delete');
  return next throws_ok(format($q$update public.vouchers set status = 'draft' where id = %L$q$, v_rc), 'P0001', 'DOCUMENT_NOT_DRAFT', 'the guard: no way back to draft');
  -- the engine refuses a second entry for the same source
  return next throws_ok(format($q$select private.post_journal(%L, %L, (now() at time zone 'Africa/Khartoum')::date, 'voucher', %L, 'x', %L)$q$, v_c, (r ->> 'branch')::uuid, v_rc,
      jsonb_build_array(tests.jv_line(tests.acc_id(v_c, 'cash'), 'debit', 1), tests.jv_line(v_misc, 'credit', 1))),
    'P0001', 'DUPLICATE', 'posting the voucher source twice => DUPLICATE from the engine');
  -- a draft can be edited
  v_rc := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 5));
  perform public.voucher_save_draft(v_c, jsonb_build_object('id', v_rc, 'type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 7, 'notes', 'معدل'));
  return next is((select amount from public.vouchers where id = v_rc), 7::numeric, 'a draft is edited in place');
  return next is((select count(*)::int from public.vouchers where company_id = v_c and status = 'draft'), 1, 'no duplicate row');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('id', v_rc, 'type', 'payment', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 7))) @> '[{"field":"type","code":"immutable"}]',
    'the type of a draft cannot change');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('id', gen_random_uuid(), 'type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', v_misc, 'amount', 7)), 'P0001', 'NOT_FOUND',
    'editing an unknown id');
end $$;

-- ------------------------------------------------------------------ cancel = reversing entry (amendment E)
create or replace function tests.test_vouchers_09_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc9@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_elec uuid := tests.vc_acc((r ->> 'company')::uuid, '5222'); v_id uuid; v_orig uuid; v_res jsonb; v_rev public.journal_entries; vv public.vouchers; v_draft uuid;
begin
  v_id := tests.vc_post(v_c, tests.vc_expense(v_box, v_elec, 50000));
  select journal_entry_id into v_orig from public.vouchers where id = v_id;
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, '  ')$q$, v_c, v_id), 'P0001', 'VALIDATION_FAILED', 'a reason is required');
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, %L)$q$, v_c, v_id, repeat('س', 401)), 'P0001', 'VALIDATION_FAILED', 'reason <= 400 characters');
  return next is((select status from public.vouchers where id = v_id), 'posted', 'a refused cancel changes nothing');

  v_res := public.voucher_cancel(v_c, v_id, 'سجل بالخطأ');
  select * into vv from public.vouchers where id = v_id;
  select * into v_rev from public.journal_entries where id = vv.reversal_entry_id;
  return next is(v_res ->> 'status', 'cancelled', 'result status');
  return next is(vv.status, 'cancelled', 'voucher cancelled');
  return next is(vv.cancel_reason, 'سجل بالخطأ', 'reason stored');
  return next ok(vv.cancelled_at is not null and vv.cancelled_by = (r ->> 'user')::uuid, 'cancelled_at / cancelled_by');
  return next is(vv.number, 'EXP-MAIN-000001', 'the number is kept');
  return next is(v_rev.source_type, 'reversal', 'a reversing entry');
  return next is(v_rev.reversal_of, v_orig, 'reversal_of = the voucher entry');
  return next is((select status from public.journal_entries where id = v_orig), 'reversed', 'the original entry is reversed');
  return next is(vv.journal_entry_id, v_orig, 'the voucher keeps its original entry');
  return next is(tests.jv_bal(v_c, v_elec), 0::numeric, 'expense nets to zero');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), 0::numeric, 'cash nets to zero');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_rev.id and branch_id = vv.branch_id), 2, 'the reversal keeps the branch');
  return next is((select count(*)::int from audit.log where company_id = v_c and action = 'cancel' and table_name = 'vouchers' and record_id = v_id), 1,
    'semantic audit event cancel');
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, 'مرة أخرى')$q$, v_c, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'cancelling twice => DOCUMENT_NOT_DRAFT');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'a cancelled voucher cannot be posted');
  return next throws_ok(format($q$update public.vouchers set cancel_reason = 'x' where id = %L$q$, v_id), 'P0001', 'DOCUMENT_NOT_DRAFT', 'the guard: a cancelled voucher is final');

  -- journal_reverse is for manual entries only: a voucher's entry is cancelled through the voucher
  v_id := tests.vc_post(v_c, tests.vc_expense(v_box, v_elec, 7));
  return next throws_ok(format($q$select public.journal_reverse(%L, %L, 'x')$q$, v_c, (select journal_entry_id from public.vouchers where id = v_id)),
    'P0001', 'VALIDATION_FAILED', 'journal_reverse refuses a voucher entry');

  -- a draft is discarded without an entry
  v_draft := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 9));
  perform public.voucher_cancel(v_c, v_draft, 'لا حاجة');
  select * into vv from public.vouchers where id = v_draft;
  return next is(vv.status, 'cancelled', 'a draft can be cancelled');
  return next is(vv.journal_entry_id, null, 'no entry for a cancelled draft');
  return next is(vv.number, null, 'a cancelled draft never got a number');
  return next is(vv.draft_allocations, null, 'draft data cleared');

  -- a closed period refuses the cancel (the reversal is dated today)
  v_id := tests.vc_post(v_c, tests.vc_expense(v_box, v_elec, 11));
  perform public.fiscal_period_close(v_c, (select p.id from public.fiscal_periods p where p.company_id = v_c and tests.jv_today() between p.start_date and p.end_date));
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, 'x')$q$, v_c, v_id), 'P0001', 'PERIOD_CLOSED', 'cancel into a closed period => PERIOD_CLOSED');
  return next is((select status from public.vouchers where id = v_id), 'posted', 'nothing changed');
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 1))), 'P0001', 'PERIOD_CLOSED',
    'posting a voucher dated in a closed period => PERIOD_CLOSED');
end $$;

-- ------------------------------------------------------------------ transfers between boxes / banks (amendment F)
create or replace function tests.test_vouchers_10_transfer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc10@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_mgr uuid := tests.create_user('vc10m@x.test'); v_mgr2 uuid := tests.create_user('vc10m2@x.test'); v_acct uuid := tests.create_user('vc10a@x.test');
  v_b2 uuid; v_box2 uuid; v_bank jsonb; v_usd jsonb; v_t uuid; vv public.vouchers; v_acc2 uuid;
begin
  v_b2 := (public.branch_upsert(v_c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  select id, account_id into v_box2, v_acc2 from public.cash_accounts where company_id = v_c and branch_id = v_b2;
  v_bank := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'bank', 'branch_id', v_main, 'name', 'بنك'));
  v_usd := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_b2, 'currency', 'USD', 'name', 'دولار'));
  perform tests.add_member(v_c, v_mgr, 'branch_manager', array['MAIN']);
  perform tests.add_member(v_c, v_mgr2, 'branch_manager', array['MAIN', 'B2']);
  perform tests.add_member(v_c, v_acct, 'accountant', array['MAIN']);

  -- main box -> B2 box: each side on its own branch
  v_t := tests.vc_post(v_c, jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 10000, 'notes', 'توريد'));
  select * into vv from public.vouchers where id = v_t;
  return next is(vv.number, 'TRF-MAIN-000001', 'transfer number TRF');
  return next is(vv.branch_id, v_main, 'the voucher branch is the source box branch');
  return next is(vv.to_cash_account_id, v_box2, 'destination stored');
  return next is(tests.vc_lines(v_t), '1113:D:10000 1111:C:10000 1155:C:10000 1155:D:10000',
    'destination debit / source credit, then the inter-branch pair (Task 7b): B2 owes MAIN, MAIN is owed by B2');
  return next is(tests.jv_bal(v_c, v_acc2, v_b2), 10000::numeric, 'destination box debited on its branch');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash'), v_main), -10000::numeric, 'source box credited on its branch');
  return next is(tests.jv_bal(v_c, v_acc2, v_main), 0::numeric, 'nothing of the destination on the source branch');
  return next is((select count(*)::int from public.journal_lines where entry_id = vv.journal_entry_id and branch_id = v_b2 and debit = 10000), 1,
    'the destination line carries B2');
  return next is((select count(*)::int from public.journal_lines where entry_id = vv.journal_entry_id and branch_id = v_main and credit = 10000), 1,
    'the source line carries MAIN');
  return next is((select branch_id from public.journal_entries where id = vv.journal_entry_id), v_main, 'the entry is on the source branch');

  -- box -> bank (same branch)
  v_t := tests.vc_post(v_c, jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_bank ->> 'id', 'amount', 500.25));
  return next is(tests.vc_lines(v_t), '1123:D:500.25 1111:C:500.25', 'cash to bank');
  return next is((select number from public.vouchers where id = v_t), 'TRF-MAIN-000002', 'second transfer number');

  -- scope: both boxes' branches
  perform tests.set_claims(v_mgr);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 5)),
    'P0001', 'INSUFFICIENT_PERMISSION', 'a branch manager has no cash.vouchers.post, so no transfers');
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 5)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'the destination branch is out of scope');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      jsonb_build_object('type', 'transfer', 'cash_account_id', v_box2, 'to_cash_account_id', v_box, 'amount', 5)),
    'P0001', 'BRANCH_OUT_OF_SCOPE', 'the source branch is out of scope');
  perform tests.set_claims((r ->> 'user')::uuid);
  v_t := tests.vc_save(v_c, jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 5));
  perform tests.set_claims(v_acct);
  return next throws_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_t), 'P0001', 'BRANCH_OUT_OF_SCOPE', 'posting needs both branches in scope');
  return next throws_ok(format($q$select public.voucher_cancel(%L, %L, 'x')$q$, v_c, v_t), 'P0001', 'BRANCH_OUT_OF_SCOPE', 'cancelling needs both branches in scope');
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.set_claims(tests.create_user('vc10z@x.test'));
  perform tests.set_claims(v_acct);
  -- an accountant with both branches does it, cancel included
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.add_member(v_c, tests.create_user('vc10b@x.test'), 'accountant', array['MAIN', 'B2']);
  perform tests.set_claims((select user_id from public.company_members where company_id = v_c and role = 'accountant' and all_branches = false
                              and exists (select 1 from public.member_branches mb where mb.member_id = company_members.id and mb.branch_id = v_b2)));
  return next lives_ok(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_t), 'both branches in scope => ok');
  return next lives_ok(format($q$select public.voucher_cancel(%L, %L, 'تراجع')$q$, v_c, v_t), 'and the cancel');
  return next is(tests.jv_bal(v_c, v_acc2, v_b2), 10000::numeric, 'the cancelled transfer nets to zero on both sides');
  perform tests.set_claims((r ->> 'user')::uuid);

  -- validation
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box, 'amount', 5))) @> '[{"field":"to_cash_account_id","code":"same_account"}]',
    'a box cannot transfer to itself');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_usd ->> 'id', 'amount', 5))) @> '[{"field":"to_cash_account_id","code":"currency_mismatch"}]',
    'both boxes must have the same currency');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'amount', 5))) @> '[{"field":"to_cash_account_id","code":"required"}]',
    'destination required');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', gen_random_uuid(), 'amount', 5))) @> '[{"field":"to_cash_account_id","code":"not_found"}]',
    'unknown destination');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_box2, 'amount', 5, 'counter_account_id', tests.vc_acc(v_c, '5222')))) @> '[{"field":"counter_account_id","code":"not_allowed"}]',
    'a transfer has no counter account');
  -- the destination box deactivated after the draft: the post refuses
  v_t := tests.vc_save(v_c, jsonb_build_object('type', 'transfer', 'cash_account_id', v_box, 'to_cash_account_id', v_bank ->> 'id', 'amount', 5));
  update public.cash_accounts set is_active = false where id = (v_bank ->> 'id')::uuid;
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_t)) @> '[{"field":"to_cash_account_id","code":"inactive"}]',
    'post re-checks that the destination is still active');
end $$;

-- ------------------------------------------------------------------ USD vouchers: one rate per voucher, read once
create or replace function tests.test_vouchers_11_usd_rates()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc11@x.test', null); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid;
  v_usd jsonb; v_elec uuid := tests.vc_acc((r ->> 'company')::uuid, '5222'); v_id uuid; vv public.vouchers; v_res jsonb; v_e uuid; v_old uuid;
begin
  v_usd := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'دولار'));
  v_id := tests.vc_save(v_c, tests.vc_expense((v_usd ->> 'id')::uuid, v_elec, 100.5));
  select * into vv from public.vouchers where id = v_id;
  return next is(vv.currency, 'USD', 'the voucher currency is the box currency');
  return next is(vv.exchange_rate, null, 'a USD draft has no rate yet');
  return next is(vv.amount_base, null, 'and no base amount');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense((v_usd ->> 'id')::uuid, v_elec, 1.00005)))
                 @> '[{"field":"amount","code":"invalid"}]', 'a USD amount takes at most 4 decimals');
  -- no rate at all
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"exchange_rate","code":"missing"}]',
    'no USD rate => VALIDATION_FAILED exchange_rate/missing');
  return next is((select status from public.vouchers where id = v_id), 'draft', 'still a draft');

  perform public.exchange_rate_set(v_c, 'USD', 2650);
  v_res := public.voucher_post(v_c, v_id);
  select * into vv from public.vouchers where id = v_id;
  return next is(vv.exchange_rate, 2650::numeric, 'the rate in force at posting');
  return next is(vv.amount_base, 266325::numeric, 'amount_base = round_money(100.5 x 2650)');
  return next is(tests.vc_lines(v_id), '5222:D:266325 1113:C:266325', 'lines in SDG');
  return next is((select count(*)::int from public.journal_lines where entry_id = vv.journal_entry_id and currency = 'USD' and amount_currency = 100.5 and exchange_rate = 2650), 2,
    'both lines keep the USD amount and the one rate');
  return next is(v_res -> 'warnings', '[]'::jsonb, 'a fresh rate => no warning');
  return next is((select count(distinct exchange_rate)::int from public.journal_lines where entry_id = vv.journal_entry_id), 1, 'one rate per document');
  -- a stale rate warns, does not fail
  update public.exchange_rates set effective_at = now() - interval '3 days' where company_id = v_c;
  v_res := public.voucher_post(v_c, tests.vc_save(v_c, tests.vc_expense((v_usd ->> 'id')::uuid, v_elec, 10)));
  return next is(v_res -> 'warnings' -> 0 ->> 'code', 'RATE_STALE', 'a rate older than 24 hours => RATE_STALE warning');
  return next is(v_res -> 'warnings' -> 0 -> 'detail' ->> 'currency', 'USD', 'warning names the currency');
  -- a new rate applies to later vouchers only
  perform public.exchange_rate_set(v_c, 'USD', 2700);
  v_old := tests.vc_post(v_c, tests.vc_expense((v_usd ->> 'id')::uuid, v_elec, 10));
  return next is((select exchange_rate from public.vouchers where id = v_old), 2700::numeric, 'the new rate');
  return next is((select exchange_rate from public.vouchers where id = v_id), 2650::numeric, 'the old voucher keeps its rate');
  -- an SDG expense from the SDG main box is unaffected
  v_id := tests.vc_post(v_c, tests.vc_expense((r ->> 'box')::uuid, v_elec, 10));
  return next is((select exchange_rate from public.vouchers where id = v_id), 1::numeric, 'SDG vouchers: rate 1');
end $$;

-- ------------------------------------------------------------------ settlement: the fx difference (amendment A)
-- Allocations are in the DOCUMENT currency; the voucher may be an SDG one (USD document paid in SDG) or a USD one.
create or replace function tests.test_vouchers_12_fx_settlement_customer()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc12@x.test', 2700); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_sdg uuid := (r ->> 'box')::uuid;
  v_usd jsonb; v_cust uuid := tests.party(v_c, 'customer', null, 'USD'); v_doc uuid; v_id uuid; v_doc2 uuid; v_doc3 uuid; al public.voucher_allocations;
begin
  perform tests.vc_fake_docs();
  v_usd := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'دولار'));
  -- USD 100 invoiced at 2500, collected in SDG at 2700: the customer paid more SDG than it was worth => a GAIN
  v_doc := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 100);
  return next is(tests.vc_pbase(v_c, 'ar', v_cust), 250000::numeric, 'the invoice: receivable 250,000 SDG');
  return next is(tests.vc_pusd(v_c, 'ar', v_cust), 100::numeric, 'the invoice: receivable USD 100');
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 270000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 100))));
  select * into al from public.voucher_allocations where voucher_id = v_id;
  return next is(al.fx_diff_base, 20000::numeric, 'fx_diff_base = 100 x (2700 - 2500) = 20000');
  return next is(al.amount, 100::numeric, 'allocation amount in the document currency');
  return next is(al.currency, 'USD', 'allocation currency = the document currency');
  return next is(al.rate_doc, 2500::numeric, 'rate_doc');
  return next is(al.rate_pay, 2700::numeric, 'rate_pay');
  return next is(al.amount_base, 270000::numeric, 'amount_base at the payment rate');
  return next is(al.branch_id, v_main, 'allocation carries the voucher branch');
  return next is(tests.vc_lines(v_id), '1111:D:270000 1131:D:20000 1131:C:270000 4211:C:20000',
    'cash 270,000 / AR USD 100 at 2700 / SDG adjustment 20,000 on the same account / 20,000 to fx_gain (4211, credit)');
  return next is(tests.vc_pbase(v_c, 'ar', v_cust), 0::numeric, 'the party account clears in base');
  return next is(tests.vc_pusd(v_c, 'ar', v_cust), 0::numeric, 'and in USD');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'fx_gain')), -20000::numeric, 'fx_gain credited');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'fx_loss')), 0::numeric, 'fx_loss untouched');
  return next is((select count(*)::int from public.journal_lines l join public.vouchers v on v.journal_entry_id = l.entry_id
                   where v.id = v_id and l.account_id = tests.acc_id(v_c, 'ar') and l.party_id = v_cust), 2, 'both AR lines carry the party');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), 270000::numeric, 'cash in SDG');

  -- collected at a LOWER rate: a loss, the adjustment goes the other way
  perform public.exchange_rate_set(v_c, 'USD', 2400);
  v_doc2 := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 240000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc2, 'amount', 100))));
  return next is((select fx_diff_base from public.voucher_allocations where voucher_id = v_id), -10000::numeric, 'a lower rate gives a negative difference');
  return next is(tests.vc_lines(v_id), '1111:D:240000 5511:D:10000 1131:C:240000 1131:C:10000', 'loss to fx_loss (5511, debit), adjustment on the credit side');
  return next is(tests.vc_pbase(v_c, 'ar', v_cust), 0::numeric, 'cleared in base (rate down)');
  return next is(tests.vc_pusd(v_c, 'ar', v_cust), 0::numeric, 'cleared in USD (rate down)');

  -- the same from a USD box
  perform public.exchange_rate_set(v_c, 'USD', 2700);
  v_doc3 := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_usd ->> 'id', 'party_type', 'customer', 'party_id', v_cust,
            'amount', 100, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc3, 'amount', 100))));
  return next is(tests.vc_lines(v_id), '1113:D:270000 1131:D:20000 1131:C:270000 4211:C:20000', 'USD box: same lines');
  return next is(tests.vc_pbase(v_c, 'ar', v_cust), 0::numeric, 'USD box: cleared in base');
  return next is(tests.vc_pusd(v_c, 'ar', v_cust), 0::numeric, 'USD box: cleared in USD');
  return next is((select count(*)::int from public.journal_lines l join public.vouchers v on v.journal_entry_id = l.entry_id
                   where v.id = v_id and l.currency = 'USD' and l.amount_currency = 100 and l.exchange_rate = 2700), 2, 'USD box: cash and AR lines are USD 100 at 2700');

  -- partly allocated from an SDG box: 60 USD of an amount of 270,000; the rest stays on account in SDG
  v_doc := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 270000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 60))));
  return next is(tests.vc_lines(v_id), '1111:D:270000 1131:D:12000 1131:C:162000 1131:C:108000 4211:C:12000',
    '60 USD allocated (162,000), the remaining 108,000 on account, difference 60 x 200 = 12,000');

  -- two documents with different rates, one voucher
  v_doc2 := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 20);
  v_doc3 := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2600, 30);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 135000, 'allocations', jsonb_build_array(
               jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc2, 'amount', 20),
               jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc3, 'amount', 30))));
  return next is((select string_agg(fx_diff_base::text, ',' order by fx_diff_base) from public.voucher_allocations where voucher_id = v_id), '3000.0000,4000.0000',
    'each allocation has its own difference (20 x 200, 30 x 100)');
  return next is(tests.vc_lines(v_id), '1111:D:135000 1131:D:7000 1131:C:135000 4211:C:7000', 'the differences are summed; nothing left on account');

  -- an SDG document: no fx lines
  v_doc := tests.vc_inv(v_c, v_cust, 'sales', 'SDG', 1, 5000);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 5000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 5000))));
  return next is(tests.vc_lines(v_id), '1111:D:5000 1131:C:5000', 'SDG document: no difference, no fx line');
  return next is((select fx_diff_base from public.voucher_allocations where voucher_id = v_id), 0::numeric, 'fx_diff_base 0');
  -- a USD document paid at the same rate: the party line is still USD, no adjustment
  v_doc := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2700, 10);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust,
            'amount', 27000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 10))));
  return next is(tests.vc_lines(v_id), '1111:D:27000 1131:C:27000', 'same rate => no adjustment, no fx line');
  return next is((select count(*)::int from public.journal_lines l join public.vouchers v on v.journal_entry_id = l.entry_id where v.id = v_id and l.currency = 'USD'), 1,
    'the party line is USD');
end $$;

create or replace function tests.test_vouchers_13_fx_settlement_supplier()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc13@x.test', 2700); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_sdg uuid := (r ->> 'box')::uuid;
  v_usd jsonb; v_sup uuid := tests.party(v_c, 'supplier', null, 'USD'); v_doc uuid; v_id uuid;   -- T005-3: a real supplier
begin
  perform tests.vc_fake_docs();
  v_usd := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'دولار'));
  -- the owner's example: a USD 100 invoice at 2500, paid from an SDG box at 2700 => 20,000
  v_doc := tests.vc_inv(v_c, v_sup, 'purchase', 'USD', 2500, 100);
  return next is(tests.vc_pbase(v_c, 'ap', v_sup), -250000::numeric, 'the invoice: payable 250,000 SDG');
  return next is(tests.vc_pusd(v_c, 'ap', v_sup), -100::numeric, 'the invoice: payable USD 100');
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_sdg, 'party_type', 'supplier', 'party_id', v_sup,
            'amount', 270000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_purchase_doc', 'document_id', v_doc, 'amount', 100))));
  return next is((select fx_diff_base from public.voucher_allocations where voucher_id = v_id), 20000::numeric, 'fx_diff_base = 20000 (the brief)');
  return next is(tests.vc_lines(v_id), '2111:D:270000 5511:D:20000 1111:C:270000 2111:C:20000',
    'paying at a higher rate is a LOSS: Cr cash 270,000 / Dr AP USD 100 at 2700 / Cr AP SDG 20,000 (same party) / Dr 5511 20,000');
  return next is(tests.vc_pbase(v_c, 'ap', v_sup), 0::numeric, 'the payable clears in base');
  return next is(tests.vc_pusd(v_c, 'ap', v_sup), 0::numeric, 'and in USD');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'fx_loss')), 20000::numeric, 'fx_loss debited');
  return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'fx_gain')), 0::numeric, 'fx_gain untouched');
  return next is((select count(*)::int from public.journal_lines l join public.vouchers v on v.journal_entry_id = l.entry_id
                   where v.id = v_id and l.account_id = tests.acc_id(v_c, 'ap') and l.party_type = 'supplier' and l.party_id = v_sup), 2, 'both AP lines carry the party');

  -- paid at a lower rate: a gain, signs flip
  perform public.exchange_rate_set(v_c, 'USD', 2400);
  v_doc := tests.vc_inv(v_c, v_sup, 'purchase', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_sdg, 'party_type', 'supplier', 'party_id', v_sup,
            'amount', 240000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_purchase_doc', 'document_id', v_doc, 'amount', 100))));
  return next is((select fx_diff_base from public.voucher_allocations where voucher_id = v_id), -10000::numeric, 'a lower rate gives a negative difference');
  return next is(tests.vc_lines(v_id), '2111:D:240000 2111:D:10000 1111:C:240000 4211:C:10000', 'paying at a lower rate is a GAIN (4211, credit)');
  return next is(tests.vc_pbase(v_c, 'ap', v_sup), 0::numeric, 'cleared in base (rate down)');
  return next is(tests.vc_pusd(v_c, 'ap', v_sup), 0::numeric, 'cleared in USD (rate down)');

  -- from a USD box
  perform public.exchange_rate_set(v_c, 'USD', 2700);
  v_doc := tests.vc_inv(v_c, v_sup, 'purchase', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_usd ->> 'id', 'party_type', 'supplier', 'party_id', v_sup,
            'amount', 100, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_purchase_doc', 'document_id', v_doc, 'amount', 100))));
  return next is(tests.vc_lines(v_id), '2111:D:270000 5511:D:20000 1113:C:270000 2111:C:20000', 'USD box: same lines');
  return next is(tests.vc_pbase(v_c, 'ap', v_sup), 0::numeric, 'USD box: cleared in base');
  return next is(tests.vc_pusd(v_c, 'ap', v_sup), 0::numeric, 'USD box: cleared in USD');
  perform public.exchange_rate_set(v_c, 'USD', 2400);
  v_doc := tests.vc_inv(v_c, v_sup, 'purchase', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_usd ->> 'id', 'party_type', 'supplier', 'party_id', v_sup,
            'amount', 100, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_purchase_doc', 'document_id', v_doc, 'amount', 100))));
  return next is(tests.vc_lines(v_id), '2111:D:240000 2111:D:10000 1113:C:240000 4211:C:10000', 'USD box, rate down: signs flip');
  -- a payment without allocations: the payable is debited as paid, in the box currency
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_usd ->> 'id', 'party_type', 'supplier', 'party_id', v_sup, 'amount', 10));
  perform tests.vc_post_yes(v_c, v_id, 10);   -- T014-3: nothing is owed, his yes to 10
  return next is(tests.vc_lines(v_id), '2111:D:24000 1113:C:24000', 'no allocations: no fx line');
  return next is((select count(*)::int from public.journal_lines l where l.entry_id = (select journal_entry_id from public.vouchers where id = v_id) and l.currency = 'USD'), 2,
    'no allocations: the party line keeps the USD amount like the box line');
  -- an SDG settlement of an SDG document
  v_doc := tests.vc_inv(v_c, v_sup, 'purchase', 'SDG', 1, 5000);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_sdg, 'party_type', 'supplier', 'party_id', v_sup,
            'amount', 5000, 'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_purchase_doc', 'document_id', v_doc, 'amount', 5000))));
  return next is(tests.vc_lines(v_id), '2111:D:5000 1111:C:5000', 'SDG settlement: no difference');
  return next is((select fx_diff_base from public.voucher_allocations where voucher_id = v_id), 0::numeric, 'fx_diff_base 0');
  -- employee party goes to the advances account (T005 Task 7: the employee must exist)
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'payment', 'cash_account_id', v_sdg, 'party_type', 'employee', 'party_id', tests.party(v_c, 'employee'), 'amount', 300));
  return next is(tests.vc_lines(v_id), '1151:D:300 1111:C:300', 'a payment to an employee debits employee_advances');
end $$;

-- ------------------------------------------------------------------ allocate_settlement: validation, open amount, cancel releases
create or replace function tests.test_vouchers_14_allocate_settlement()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc14@x.test', 2700); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_sdg uuid := (r ->> 'box')::uuid;
  v_o jsonb := tests.vc_new('vc14o@x.test', 2700);
  v_usd jsonb; v_cust uuid := tests.party(v_c, 'customer', null, 'USD'); v_doc uuid; v_id uuid; v_id2 uuid; v_sum numeric; v_alloc jsonb; v_err jsonb;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  perform tests.vc_fake_docs();
  v_usd := public.cash_account_upsert(v_c, jsonb_build_object('kind', 'cash', 'branch_id', v_main, 'currency', 'USD', 'name', 'دولار'));
  v_doc := tests.vc_doc(v_c, v_cust, 'USD', 2500, 100);

  -- direct call: returns the signed total and writes the rows (USD rate = current_rate for an SDG voucher)
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 270000));
  v_sum := private.allocate_settlement(v_c, v_id, jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 100)));
  return next is(v_sum, 20000::numeric, 'allocate_settlement returns the signed base difference');
  return next is((select count(*)::int from public.voucher_allocations where voucher_id = v_id), 1, 'and writes the allocation row');
  return next is(private.allocate_settlement(v_c, v_id, '[]'::jsonb), 0::numeric, 'no allocations => 0');
  return next is(private.document_allocated(v_c, 'test_sales_doc', v_doc), 0::numeric, 'a draft voucher does not count as settled');

  -- save_draft refuses malformed allocations
  foreach v_alloc in array array[
    jsonb_build_array(jsonb_build_object('document_type', 'nope', 'document_id', v_doc, 'amount', 1)),
    jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 0)),
    jsonb_build_array(jsonb_build_object('document_type', 'test_purchase_doc', 'document_id', v_doc, 'amount', 1)),
    jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 5),
                      jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 5)),
    jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'amount', 5)),
    '{"a":1}'::jsonb] loop
    return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
        jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 270000, 'allocations', v_alloc)),
      'P0001', 'VALIDATION_FAILED', 'save_draft refuses allocations ' || left(v_alloc::text, 60));
  end loop;
  -- refused at posting
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', tests.party(v_c, 'customer', null, 'USD'), 'amount', 270000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 10))));
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"allocations","code":"party_mismatch","line":1}]',
    'a document of another customer => party_mismatch');
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 27000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', tests.vc_doc((v_o ->> 'company')::uuid, v_cust, 'USD', 2500), 'amount', 10))));
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"allocations","code":"not_found","line":1}]',
    'a document of another company => not_found');
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_usd ->> 'id', 'party_type', 'customer', 'party_id', v_cust, 'amount', 10,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', tests.vc_doc(v_c, v_cust, 'SDG', 1), 'amount', 10))));
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"allocations","code":"currency_mismatch","line":1}]',
    'an SDG document from a USD box => currency_mismatch');
  return next is((select status from public.vouchers where id = v_id), 'draft', 'a refused post leaves the draft');
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 100,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 100))));
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"allocations","code":"exceeds_amount"}]',
    'USD 100 = 270,000 SDG does not fit a voucher of 100 SDG => exceeds_amount');
  v_doc := tests.vc_doc(v_c, v_cust, 'USD', 2500, 100);
  update tests.fake_docs set is_open = false where id = v_doc;
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 270000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 10))));
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"allocations","code":"not_open","line":1}]',
    'a closed document => not_open');

  -- open amount: 60 + 40 fine, one more refused (two vouchers in sequence)
  v_doc := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 162000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 60))));
  return next is(private.document_allocated(v_c, 'test_sales_doc', v_doc), 60::numeric, '60 settled');
  v_id2 := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 108000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 40))));
  return next is(private.document_allocated(v_c, 'test_sales_doc', v_doc), 100::numeric, '60 + 40 = 100 settled');
  v_id2 := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 2700,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 1))));
  v_err := tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id2));
  return next ok(v_err @> jsonb_build_array(jsonb_build_object('field', 'allocations', 'code', 'exceeds_open', 'line', 1, 'document_id', v_doc)),
    'one more USD => exceeds_open (with the document id)');
  return next is((select count(*)::int from public.voucher_allocations where voucher_id = v_id2), 0, 'nothing was written by the refused post');

  -- cancel releases the allocation
  v_doc := tests.vc_inv(v_c, v_cust, 'sales', 'USD', 2500, 100);
  v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 270000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 100))));
  return next is(private.document_allocated(v_c, 'test_sales_doc', v_doc), 100::numeric, 'allocated 100');
  perform public.voucher_cancel(v_c, v_id, 'خطأ');
  return next is(private.document_allocated(v_c, 'test_sales_doc', v_doc), 0::numeric, 'after the cancel: document_allocated = 0');
  return next is((select count(*)::int from public.voucher_allocations where voucher_id = v_id), 1, 'the rows stay as history');
  v_id2 := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 270000,
            'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 100))));
  return next is(private.document_allocated(v_c, 'test_sales_doc', v_doc), 100::numeric, 'the document can be allocated 100 again');

  -- allocations only for a customer receipt / a supplier payment
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'payment', 'cash_account_id', v_sdg, 'party_type', 'customer', 'party_id', v_cust, 'amount', 10,
                                     'allocations', jsonb_build_array(jsonb_build_object('document_type', 'test_sales_doc', 'document_id', v_doc, 'amount', 10)))))
                 @> '[{"field":"allocations","code":"not_allowed"}]', 'allocations on a payment to a customer are not allowed');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense(v_sdg, tests.vc_acc(v_c, '5222'), 10) || jsonb_build_object('allocations', '[]'::jsonb)))
                 @> '[{"field":"allocations","code":"not_allowed"}]', 'allocations on an expense are not allowed');
  -- the allocation rows are append-only
  return next throws_ok($q$update public.voucher_allocations set amount = amount$q$, 'P0001', 'DOCUMENT_NOT_DRAFT', 'allocation rows cannot be updated');
  return next throws_ok($q$delete from public.voucher_allocations$q$, 'P0001', 'DOCUMENT_NOT_DRAFT', 'allocation rows cannot be deleted');
end $$;

-- ------------------------------------------------------------------ counter-account rules of party-less receipts / payments
create or replace function tests.test_vouchers_18_counter_account_rules()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc18@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_acct uuid := tests.create_user('vc18a@x.test'); v_b2 uuid; v_box2 uuid; v_id uuid; v_k text;
begin
  v_b2 := (public.branch_upsert(v_c, '{"code":"B2","name_ar":"فرع 2"}'::jsonb) ->> 'id')::uuid;
  select id into v_box2 from public.cash_accounts where company_id = v_c and branch_id = v_b2;
  perform tests.add_member(v_c, v_acct, 'accountant', array['B2']);

  -- the scenario: an accountant of B2 must not drain MAIN's box through the counter account
  perform tests.set_claims(v_acct);
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box2, 'counter_account_id', tests.acc_id(v_c, 'cash'), 'amount', 5)))
                 @> '[{"field":"counter_account_id","code":"not_allowed"}]', 'B2 receipt with counter = 1111 (MAIN''s box) => not_allowed');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'payment', 'cash_account_id', v_box2, 'counter_account_id', tests.acc_id(v_c, 'cash'), 'amount', 5)))
                 @> '[{"field":"counter_account_id","code":"not_allowed"}]', 'and a payment');
  perform tests.set_claims((r ->> 'user')::uuid);
  -- any box / bank account, and every system account, is refused
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', (select account_id from public.cash_accounts where id = v_box2), 'amount', 5)))
                 @> '[{"field":"counter_account_id","code":"not_allowed"}]', 'another branch''s box account (1113) => not_allowed');
  foreach v_k in array array['1131', '2111', '3212', '1141', '4211', '5511', '1121'] loop
    return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                    jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', tests.vc_acc(v_c, v_k), 'amount', 5)))
                   @> '[{"field":"counter_account_id","code":"not_allowed"}]', v_k || ' (system account) without a party => not_allowed');
  end loop;
  -- a bank account created through the RPC is a box too
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  jsonb_build_object('type', 'payment', 'cash_account_id', v_box, 'counter_account_id',
                    (public.cash_account_upsert(v_c, jsonb_build_object('kind', 'bank', 'branch_id', v_main, 'name', 'بنك')) ->> 'account_id')::uuid, 'amount', 5)))
                 @> '[{"field":"counter_account_id","code":"not_allowed"}]', 'a bank account => not_allowed');
  -- ordinary non-system leaves still work
  foreach v_k in array array['3111', '4213', '1112', '5221'] loop
    v_id := tests.vc_post(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', tests.vc_acc(v_c, v_k), 'amount', 5));
    return next is((select status from public.vouchers where id = v_id), 'posted', v_k || ' is an ordinary account => posted');
  end loop;
  -- re-checked at posting: a draft whose counter account became a control account is refused
  v_id := tests.vc_save(v_c, jsonb_build_object('type', 'receipt', 'cash_account_id', v_box, 'counter_account_id', tests.vc_acc(v_c, '4213'), 'amount', 5));
  update public.vouchers set counter_account_id = tests.vc_acc(v_c, '1131') where id = v_id;
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"counter_account_id","code":"not_allowed"}]',
    'voucher_post re-checks the counter account (system account)');
  update public.vouchers set counter_account_id = (select account_id from public.cash_accounts where id = v_box2) where id = v_id;
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"counter_account_id","code":"not_allowed"}]',
    'voucher_post re-checks the counter account (a box)');
  update public.vouchers set counter_account_id = tests.vc_acc(v_c, '4213') where id = v_id;
  update public.accounts set is_active = false where id = tests.vc_acc(v_c, '4213');
  return next ok(tests.acc_err(format($q$select public.voucher_post(%L, %L)$q$, v_c, v_id)) @> '[{"field":"counter_account_id","code":"not_allowed"}]',
    'voucher_post re-checks the counter account (inactive)');
  return next is(tests.jv_bal(v_c, (select account_id from public.cash_accounts where id = v_box2)), 0::numeric, 'B2''s box was never touched');
end $$;

-- ------------------------------------------------------------------ attachments (amendment H)
create or replace function tests.test_vouchers_15_attachments()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc15@x.test'); v_c uuid := (r ->> 'company')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_o uuid := (tests.vc_new('vc15o@x.test') ->> 'company')::uuid; v_elec uuid; v_path text; v_id uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_elec := tests.vc_acc(v_c, '5222');
  v_path := v_c::text || '/vouchers/' || gen_random_uuid()::text || '/receipt.jpg';
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', v_path)));
  return next is((select attachment_path from public.vouchers where id = v_id), v_path, 'a path under the company prefix is kept');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', v_o::text || '/vouchers/x/receipt.jpg'))))
                 @> '[{"field":"attachment_path","code":"invalid"}]', 'another company''s prefix => VALIDATION_FAILED attachment_path');
  return next throws_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
      tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', v_o::text || '/vouchers/x/receipt.jpg'))), 'P0001', 'VALIDATION_FAILED', 'error code');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', 'receipt.jpg')))) @> '[{"field":"attachment_path","code":"invalid"}]',
    'no prefix');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', v_c::text || '/../' || v_o::text || '/x.jpg')))) @> '[{"field":"attachment_path","code":"invalid"}]',
    'path traversal');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', v_c::text || '/' || repeat('a', 500))))) @> '[{"field":"attachment_path","code":"invalid"}]',
    'too long');
  return next ok(tests.acc_err(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c,
                  tests.vc_expense(v_box, v_elec, 10, jsonb_build_object('attachment_path', 5)))) @> '[{"field":"attachment_path","code":"invalid"}]',
    'not a string');
  return next lives_ok(format($q$select public.voucher_save_draft(%L, %L)$q$, v_c, tests.vc_expense(v_box, v_elec, 10, '{"attachment_path":null}')), 'null clears');
  -- an edit may drop the attachment
  perform public.voucher_save_draft(v_c, tests.vc_expense(v_box, v_elec, 10) || jsonb_build_object('id', v_id));
  return next is((select attachment_path from public.vouchers where id = v_id), null, 'editing without the path clears it');
end $$;

-- ------------------------------------------------------------------ RLS, grants, signatures, audit
create or replace function tests.test_vouchers_16_rls_grants_signatures()
returns setof text language plpgsql as $$
declare
  v_t text; v_sigs text[] := array['cash_account_upsert(uuid,jsonb)', 'voucher_save_draft(uuid,jsonb)', 'voucher_post(uuid,uuid)', 'voucher_cancel(uuid,uuid,text)'];
  v_s text;
begin
  foreach v_t in array array['cash_accounts', 'vouchers', 'voucher_allocations'] loop
    return next ok((select c.relrowsecurity and c.relforcerowsecurity from pg_class c where c.oid = ('public.' || v_t)::regclass), v_t || ': RLS enabled and forced');
    return next is((select count(*)::int from pg_policies where schemaname = 'public' and tablename = v_t and cmd = 'SELECT' and roles = array['authenticated']::name[] and permissive = 'PERMISSIVE'), 1,
      v_t || ': one select policy to authenticated');
    return next is((select count(*)::int from pg_policies where schemaname = 'public' and tablename = v_t and cmd <> 'SELECT'), 0, v_t || ': no write policy');
    return next ok(has_table_privilege('authenticated', 'public.' || v_t, 'SELECT'), v_t || ': authenticated can select');
    return next ok(not has_table_privilege('authenticated', 'public.' || v_t, 'INSERT') and not has_table_privilege('authenticated', 'public.' || v_t, 'UPDATE')
                   and not has_table_privilege('authenticated', 'public.' || v_t, 'DELETE'), v_t || ': no write grants');
    return next ok(not has_table_privilege('anon', 'public.' || v_t, 'SELECT'), v_t || ': anon has nothing');
    return next ok(exists (select 1 from pg_trigger t where t.tgrelid = ('public.' || v_t)::regclass and t.tgfoid = 'private.audit_trigger'::regproc), v_t || ': audit trigger');
  end loop;
  foreach v_s in array v_sigs loop
    return next ok((select p.prosecdef from pg_proc p where p.oid = ('public.' || v_s)::regprocedure), v_s || ': security definer');
    return next ok((select p.proconfig @> array['search_path=""'] from pg_proc p where p.oid = ('public.' || v_s)::regprocedure), v_s || ': search_path pinned');
    return next ok(has_function_privilege('authenticated', ('public.' || v_s)::regprocedure, 'execute'), v_s || ': authenticated can execute');
    return next ok(not has_function_privilege('anon', ('public.' || v_s)::regprocedure, 'execute'), v_s || ': anon cannot');
    return next ok(position('private.authorize(' in (select p.prosrc from pg_proc p where p.oid = ('public.' || v_s)::regprocedure)) > 0, v_s || ': calls private.authorize(');
  end loop;
  foreach v_s in array array['private.allocate_settlement(uuid,uuid,jsonb,timestamp with time zone)', 'private.document_allocated(uuid,text,uuid)', 'private.create_cash_account(uuid,uuid,text,text,text,text,boolean)'] loop
    return next ok(not has_function_privilege('authenticated', v_s::regprocedure, 'execute') and not has_function_privilege('anon', v_s::regprocedure, 'execute'),
      v_s || ': not executable by API roles');
  end loop;
  return next ok(not has_table_privilege('authenticated', 'private.settlement_sources', 'SELECT'),
    'the settlement registry is private');
  -- the existing signatures stay
  return next ok(to_regprocedure('public.branch_upsert(uuid,jsonb)') is not null and to_regprocedure('public.onboarding_create_company(jsonb)') is not null,
    'branch_upsert and onboarding_create_company keep their signatures');
  return next is((select pg_get_function_result(p.oid) from pg_proc p where p.oid = 'public.voucher_post(uuid,uuid)'::regprocedure), 'jsonb', 'RPCs return jsonb');
end $$;

-- ------------------------------------------------------------------ constraints
create or replace function tests.test_vouchers_17_constraints()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc17@x.test'); v_c uuid := (r ->> 'company')::uuid; v_main uuid := (r ->> 'branch')::uuid; v_box uuid := (r ->> 'box')::uuid;
  v_o jsonb := tests.vc_new('vc17o@x.test'); v_elec uuid; v_id uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_elec := tests.vc_acc(v_c, '5222');
  v_id := tests.vc_save(v_c, tests.vc_expense(v_box, v_elec, 10));
  return next throws_ok(format($q$update public.vouchers set amount = 0 where id = %L$q$, v_id), '23514', null, 'amount > 0');
  return next throws_ok(format($q$update public.vouchers set type = 'refund' where id = %L$q$, v_id), '23514', null, 'type check');
  return next throws_ok(format($q$update public.vouchers set status = 'done' where id = %L$q$, v_id), '23514', null, 'status check');
  return next throws_ok(format($q$update public.vouchers set status = 'posted' where id = %L$q$, v_id), '23514', null, 'posted needs a number and an entry');
  return next throws_ok(format($q$update public.vouchers set party_type = 'customer' where id = %L$q$, v_id), '23514', null, 'party type needs party id');
  return next throws_ok(format($q$update public.vouchers set cash_account_id = %L where id = %L$q$, (v_o ->> 'box')::uuid, v_id), '23503', null,
    'composite FK: a box of another company');
  return next throws_ok(format($q$update public.vouchers set counter_account_id = %L where id = %L$q$, tests.vc_acc((v_o ->> 'company')::uuid, '5222'), v_id), '23503', null,
    'composite FK: an account of another company');
  return next throws_ok(format($q$update public.vouchers set branch_id = %L where id = %L$q$, (v_o ->> 'branch')::uuid, v_id), '23503', null,
    'composite FK: a branch of another company');
  return next throws_ok(format($q$insert into public.cash_accounts (company_id, branch_id, account_id, kind, currency, name) values (%L, %L, %L, 'cash', 'SDG', 'مكرر')$q$,
      v_c, v_main, tests.acc_id(v_c, 'cash')), '23505', null, 'one box per account');
  return next throws_ok(format($q$insert into public.cash_accounts (company_id, branch_id, account_id, kind, currency, name) values (%L, %L, %L, 'safe', 'SDG', 'x')$q$,
      v_c, v_main, tests.vc_acc(v_c, '1112')), '23514', null, 'kind check');
  return next throws_ok(format($q$insert into public.cash_accounts (company_id, branch_id, account_id, kind, currency, name) values (%L, %L, %L, 'cash', 'SDG', 'x')$q$,
      v_c, v_main, tests.vc_acc((v_o ->> 'company')::uuid, '1112')), '23503', null, 'cash_accounts composite FK: an account of another company');
  -- number uniqueness inside a company
  perform public.voucher_post(v_c, v_id);
  return next is((select count(*)::int from public.vouchers where company_id = v_c and number = 'EXP-MAIN-000001'), 1, 'one voucher has the number');
  return next throws_ok(format($q$insert into public.vouchers (company_id, branch_id, type, status, number, voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount, amount_base, posted_at, journal_entry_id)
      select company_id, branch_id, type, 'posted', number, voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount, amount_base, posted_at, journal_entry_id
        from public.vouchers where id = %L$q$, v_id), '23505', null, 'number is unique per company');
end $$;

-- ------------------------------------------------------------------ cancelling a settlement restores party and fx balances
create or replace function tests.test_vouchers_19_cancel_restores_balances()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.vc_new('vc19@x.test', 2700); v_c uuid := (r ->> 'company')::uuid; v_sdg uuid := (r ->> 'box')::uuid;
  v_party uuid; v_doc uuid; v_id uuid; vv public.vouchers; v_k text; v_t text; v_pk text; v_fx text; v_cash_before numeric; v_pb numeric; v_pu numeric; v_fb numeric;
  v_orig int; v_mirror int;
begin
  perform tests.vc_fake_docs();
  foreach v_t in array array['payment', 'receipt'] loop
    v_party := tests.party(v_c, case when v_t = 'payment' then 'supplier' else 'customer' end, null, 'USD');   -- T005-3: a real party
    v_pk := case when v_t = 'payment' then 'ap' else 'ar' end;
    v_fx := case when v_t = 'payment' then 'fx_loss' else 'fx_gain' end;
    v_doc := tests.vc_inv(v_c, v_party, case when v_t = 'payment' then 'purchase' else 'sales' end, 'USD', 2500, 100);
    v_pb := tests.vc_pbase(v_c, v_pk, v_party); v_pu := tests.vc_pusd(v_c, v_pk, v_party);
    v_fb := tests.jv_bal(v_c, tests.acc_id(v_c, v_fx)); v_cash_before := tests.jv_bal(v_c, tests.acc_id(v_c, 'cash'));

    v_id := tests.vc_post(v_c, jsonb_build_object('type', v_t, 'cash_account_id', v_sdg, 'party_type', case when v_t = 'payment' then 'supplier' else 'customer' end,
              'party_id', v_party, 'amount', 270000, 'allocations', jsonb_build_array(jsonb_build_object(
                'document_type', case when v_t = 'payment' then 'test_purchase_doc' else 'test_sales_doc' end, 'document_id', v_doc, 'amount', 100))));
    return next is(tests.vc_pbase(v_c, v_pk, v_party), 0::numeric, v_t || ': settled, the party account is clear in base');
    return next isnt(tests.jv_bal(v_c, tests.acc_id(v_c, v_fx)), v_fb, v_t || ': the fx account moved');
    perform public.voucher_cancel(v_c, v_id, 'إلغاء');
    select * into vv from public.vouchers where id = v_id;

    return next is(tests.vc_pbase(v_c, v_pk, v_party), v_pb, v_t || ': party base balance back to its pre-voucher value');
    return next is(tests.vc_pusd(v_c, v_pk, v_party), v_pu, v_t || ': party USD balance back to its pre-voucher value');
    return next is(tests.jv_bal(v_c, tests.acc_id(v_c, v_fx)), v_fb, v_t || ': ' || v_fx || ' back to its pre-voucher balance');
    return next is(tests.jv_bal(v_c, tests.acc_id(v_c, 'cash')), v_cash_before, v_t || ': the cash box is back');
    return next is(vv.status, 'cancelled', v_t || ': voucher cancelled');
    return next is((select status from public.journal_entries where id = vv.journal_entry_id), 'reversed', v_t || ': its entry is reversed');
    return next is((select reversal_of from public.journal_entries where id = vv.reversal_entry_id), vv.journal_entry_id, v_t || ': the reversal points at the entry');

    -- the reversal mirrors the original line by line: same account, branch, party, currency, amount_currency, rate; sides swapped
    select count(*)::int into v_orig from public.journal_lines where entry_id = vv.journal_entry_id;
    select count(*)::int into v_mirror
      from public.journal_lines o join public.journal_lines x
        on x.entry_id = vv.reversal_entry_id and x.account_id = o.account_id and x.branch_id = o.branch_id
       and x.party_id is not distinct from o.party_id and x.party_type is not distinct from o.party_type
       and x.currency = o.currency and x.amount_currency = o.amount_currency and x.exchange_rate = o.exchange_rate
       and x.debit = o.credit and x.credit = o.debit
     where o.entry_id = vv.journal_entry_id;
    return next is(v_orig, 4, v_t || ': the settlement entry has the cash, party (USD), adjustment and fx lines');
    return next is(v_mirror, v_orig, v_t || ': every original line has its mirror in the reversal');
    return next is((select count(*)::int from public.journal_lines where entry_id = vv.reversal_entry_id), v_orig, v_t || ': and the reversal has no other line');
    return next is(private.document_allocated(v_c, case when v_t = 'payment' then 'test_purchase_doc' else 'test_sales_doc' end, v_doc), 0::numeric,
      v_t || ': the document is open again');
  end loop;
end $$;
