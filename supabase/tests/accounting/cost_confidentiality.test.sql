-- T003 Task CC: cost confidentiality in the accounting read paths (migration 20261218000005, owner decision O5, ruling R20).
-- A member without inventory.cost.view must learn no stock cost through the books: journal entries and lines (the two select
-- policies), the general ledger, the three statements, the cash / tax / fx / inter-branch reports, journal_reverse and the audit
-- list. A journal entry is RESTRICTED when one of its lines is on a cost-sensitive account (accounts.is_cost_sensitive: the
-- accounts of the keys inventory, cogs, goods_in_transit, inventory_loss, inventory_adjust, sticky); for a draft the same test
-- runs over its JSON lines. Uses tests.acc_new_company / acc_id (accounts.test.sql) and tests.jv_* (journals.test.sql).
--
-- The cast (tests.cc_new): company A with an owner, an accountant (holds the permission), an EXTERNAL accountant and a
-- BRANCH MANAGER whose inventory.cost.view was revoked through role_override_set (both still read the books and, the external
-- accountant, the audit list), a cashier and a storekeeper (read no books at all), and a member of another company.
-- The restricted amount 61234.5 and the draft amount 7777 never appear anywhere a restricted caller can read.

-- 'jan1' | 'dec31' of the current year (Khartoum). plpgsql: tests.jv_today is created by a file that loads after this one.
create or replace function tests.cc_year(p_day text)
returns date language plpgsql stable as $$
begin
  return case p_day when 'jan1' then make_date(extract(year from tests.jv_today())::int, 1, 1)
                    else make_date(extract(year from tests.jv_today())::int, 12, 31) end;
end $$;

-- RPC / select as a user (role authenticated); returns the jsonb result and goes back to postgres
create or replace function tests.cc_rpc(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(p_user);
  execute p_sql into v;
  perform tests.as_postgres();
  return v;
end $$;

create or replace function tests.cc_count(p_user uuid, p_sql text)
returns bigint language plpgsql as $$
declare n bigint;
begin
  perform tests.as_user(p_user);
  execute p_sql into n;
  perform tests.as_postgres();
  return n;
end $$;

-- {message, detail} of the error p_sql raises as the user; null when it does not raise
create or replace function tests.cc_err(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
declare v_detail text; v_msg text;
begin
  perform tests.as_user(p_user);
  execute p_sql;
  perform tests.as_postgres();
  return null;
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_msg = message_text;
  perform tests.as_postgres();
  return jsonb_build_object('message', v_msg, 'detail', coalesce(nullif(v_detail, '')::jsonb, 'null'::jsonb));
end $$;

create or replace function tests.cc_restricted_err()   -- what a refusal carries
returns jsonb language sql immutable as
$$ select jsonb_build_object('message', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('code', 'cost_restricted')) $$;

create or replace function tests.cc_u(p_f jsonb, p_who text) returns uuid language sql immutable as $$ select (p_f ->> p_who)::uuid $$;

-- the cast and the books. p_cost = false: a company whose books hold no cost line at all.
create or replace function tests.cc_new(p_cost boolean default true)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('cc-owner-' || gen_random_uuid() || '@x.test');
  c uuid := (r ->> 'company')::uuid;
  v_o uuid := (r ->> 'user')::uuid;
  v_acc uuid := tests.create_user('cc-acc-' || gen_random_uuid() || '@x.test');
  v_ext uuid := tests.create_user('cc-ext-' || gen_random_uuid() || '@x.test');
  v_bm uuid := tests.create_user('cc-bm-' || gen_random_uuid() || '@x.test');
  v_cash uuid := tests.create_user('cc-cashier-' || gen_random_uuid() || '@x.test');
  v_sk uuid := tests.create_user('cc-store-' || gen_random_uuid() || '@x.test');
  o jsonb := tests.acc_new_company('cc-other-' || gen_random_uuid() || '@x.test');
  v_plain uuid; v_restr uuid; v_mixed uuid; v_remap uuid; v_d_r uuid; v_d_p uuid; v_5119 uuid;
  v_cashacc uuid := tests.acc_id(c, 'cash'); v_sales uuid := tests.acc_id(c, 'sales');
  v_cogs uuid := tests.acc_id(c, 'cogs'); v_inv uuid := tests.acc_id(c, 'inventory');
  v_b uuid := (r ->> 'branch')::uuid;
begin
  perform tests.add_member(c, v_acc, 'accountant');
  perform tests.add_member(c, v_ext, 'external_accountant');
  perform tests.add_member(c, v_bm, 'branch_manager');
  perform tests.add_member(c, v_cash, 'cashier');
  perform tests.add_member(c, v_sk, 'storekeeper');
  -- the owner takes the permission away from two roles
  perform tests.set_claims(v_o);
  perform public.role_override_set(c, 'external_accountant', 'inventory.cost.view', false);
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);

  -- (b) an unrestricted posted entry, dated Jan 1
  v_plain := tests.jv_post(c, jsonb_build_array(tests.jv_line(v_cashacc, 'debit', 200), tests.jv_line(v_sales, 'credit', 200)), tests.cc_year('jan1'));
  -- an unrestricted draft
  v_d_p := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text, 'description', 'مسودة عادية',
              'lines', jsonb_build_array(tests.jv_line(v_cashacc, 'debit', 55), tests.jv_line(v_sales, 'credit', 55)))) ->> 'id')::uuid;
  if p_cost then
    -- (a) a restricted posted entry (the engine's shape: Dr cogs / Cr inventory), dated Dec 31
    v_restr := tests.jv_post(c, jsonb_build_array(tests.jv_line(v_cogs, 'debit', 61234.5), tests.jv_line(v_inv, 'credit', 61234.5)), tests.cc_year('dec31'));
    -- a restricted entry that also carries cash / sales lines (all its lines are hidden together)
    v_mixed := tests.jv_post(c, jsonb_build_array(tests.jv_line(v_cashacc, 'debit', 100), tests.jv_line(v_sales, 'credit', 100),
                 tests.jv_line(v_cogs, 'debit', 40), tests.jv_line(v_inv, 'credit', 40)), tests.cc_year('dec31'));
    -- (c) a restricted draft (manual, on 5111 which is no control account), 7777
    v_d_r := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('dec31')::text, 'description', 'مسودة تكلفة',
                'lines', jsonb_build_array(tests.jv_line(v_cashacc, 'debit', 7777), tests.jv_line(v_cogs, 'credit', 7777)))) ->> 'id')::uuid;
    -- (d) an entry on an ordinary account 5119, restricted only once cogs is mapped to it (the tests do that)
    v_5119 := (public.account_upsert(c, jsonb_build_object('code', '5119', 'name_ar', 'مصروف تشغيل', 'type', 'expense',
                 'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
    v_remap := tests.jv_post(c, jsonb_build_array(tests.jv_line(v_5119, 'debit', 31), tests.jv_line(v_cashacc, 'credit', 31)), tests.cc_year('jan1'));
  end if;
  perform tests.as_postgres();
  return jsonb_build_object('c', c, 'b', v_b, 'owner', v_o, 'acc', v_acc, 'ext', v_ext, 'bm', v_bm, 'cashier', v_cash, 'store', v_sk,
    'other', o ->> 'user', 'other_c', o ->> 'company',
    'plain', v_plain, 'restr', v_restr, 'mixed', v_mixed, 'remap', v_remap, 'd_r', v_d_r, 'd_p', v_d_p, 'a5119', v_5119,
    'cash', v_cashacc, 'sales', v_sales, 'cogs', v_cogs, 'inv', v_inv);
end $$;

-- ------------------------------------------------------------------ 01 the flag comes from the template, per activity
create or replace function tests.test_cc_01_flags_from_template()
returns setof text language plpgsql as $$
declare
  v_act text; v_c uuid;
begin
  return next is((select string_agg(activity_type || ':' || code, ',' order by activity_type, code)
                    from private.coa_templates where is_cost_sensitive),
    'supermarket:1141,supermarket:1142,supermarket:5111,supermarket:5113,supermarket:5114,wholesale:1141,wholesale:1142,wholesale:5111,wholesale:5113,wholesale:5114',
    'the template carries the flag on exactly the rows of the five keys, in both charts');
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    v_c := (tests.acc_new_company('cc1' || v_act || '@x.test', v_act) ->> 'company')::uuid;
    return next is((select string_agg(code, ',' order by code) from public.accounts where company_id = v_c and is_cost_sensitive),
      '1141,1142,5111,5113,5114', v_act || ': onboarding flags 1141, 1142, 5111, 5113, 5114 and nothing else');
    return next is((select string_agg(system_key, ',' order by system_key) from public.accounts where company_id = v_c and is_cost_sensitive),
      'cogs,goods_in_transit,inventory,inventory_adjust,inventory_loss', v_act || ': they are the accounts of the five keys');
  end loop;
end $$;

-- ------------------------------------------------------------------ 02 sticky, and not editable through account_upsert
create or replace function tests.test_cc_02_flag_not_editable()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_o uuid := tests.cc_u(f, 'owner'); v_new uuid;
begin
  perform tests.set_claims(v_o);
  perform public.account_upsert(c, jsonb_build_object('id', tests.acc_id(c, 'cogs'), 'name_ar', 'تكلفة المبيعات', 'is_cost_sensitive', false));
  return next ok((select is_cost_sensitive from public.accounts where id = tests.acc_id(c, 'cogs')), 'account_upsert ignores is_cost_sensitive on an update (5111 stays flagged)');
  v_new := (public.account_upsert(c, jsonb_build_object('code', '5118', 'name_ar', 'جديد', 'type', 'expense', 'is_cost_sensitive', true,
             'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  return next ok(not (select is_cost_sensitive from public.accounts where id = v_new), 'account_upsert ignores is_cost_sensitive on create');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 03 account_mapping_set flags the target of a cost key
create or replace function tests.test_cc_03_mapping_set_flags()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_o uuid := tests.cc_u(f, 'owner'); v_a uuid; v_b uuid; v_n int;
begin
  perform tests.set_claims(v_o);
  v_a := (public.account_upsert(c, jsonb_build_object('code', '5119', 'name_ar', 'تكلفة بديلة', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  v_b := (public.account_upsert(c, jsonb_build_object('code', '5117', 'name_ar', 'مصروف آخر', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  -- a key that is not a cost key leaves the target alone
  perform public.account_mapping_set(c, 'rounding', v_b);
  return next ok(not (select is_cost_sensitive from public.accounts where id = v_b), 'mapping a non-cost key (rounding) flags nothing');
  perform public.account_mapping_set(c, 'cogs', v_a);
  return next ok((select is_cost_sensitive from public.accounts where id = v_a), 'mapping cogs flags the target');
  return next ok((select is_cost_sensitive from public.accounts where id = tests.acc_id(c, 'cogs')), 'the previous target keeps the flag (sticky)');
  select count(*) into v_n from audit.log where company_id = c and action = 'cost_flag_set' and record_id = v_a;
  return next is(v_n, 1, 'one cost_flag_set audit event');
  perform public.account_mapping_set(c, 'cogs', v_a);
  select count(*) into v_n from audit.log where company_id = c and action = 'cost_flag_set' and record_id = v_a;
  return next is(v_n, 1, 'mapping again writes no second event');
  return next is((select new_data ->> 'key' from audit.log where company_id = c and action = 'cost_flag_set' and record_id = v_a), 'cogs', 'the event names the key');
  -- a branch-level mapping of a cost key flags the target as well
  perform public.account_mapping_set(c, 'inventory_loss', v_b, (f ->> 'b')::uuid);
  return next ok((select is_cost_sensitive from public.accounts where id = v_b), 'a branch-level mapping of a cost key flags the target');
  return next is((select new_data ->> 'key' from audit.log where company_id = c and action = 'cost_flag_set' and record_id = v_b), 'inventory_loss', 'the event names that key');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 04 the two tables, the permission matrix
create or replace function tests.test_cc_04_tables_matrix()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; w text; v_n bigint;
  v_all_e bigint; v_all_l bigint;
begin
  select count(*) into v_all_e from public.journal_entries where company_id = c;
  select count(*) into v_all_l from public.journal_lines where company_id = c;
  return next is(v_all_e, 6::bigint, 'precondition: 4 posted entries (plain, restricted, mixed, 5119) and 2 drafts');
  -- who holds the permission: the whole books
  foreach w in array array['owner', 'acc'] loop
    return next is(tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.journal_entries where company_id = %L', c)), v_all_e, w || ' reads every entry');
    return next is(tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.journal_lines where company_id = %L', c)), v_all_l, w || ' reads every line');
  end loop;
  -- without it: the plain posted entry, the 5119 entry and the plain draft only; no line of a restricted entry
  foreach w in array array['ext', 'bm'] loop
    return next is(tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.journal_entries where company_id = %L', c)), 3::bigint,
      w || ': plain entry, 5119 entry, plain draft (3 entries)');
    return next is(tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.journal_lines where company_id = %L', c)), 4::bigint,
      w || ': the 4 lines of the two unrestricted posted entries');
    return next is(tests.cc_count(tests.cc_u(f, w), format($q$select count(*) from public.journal_entries where id in (%L, %L, %L)$q$,
        f ->> 'restr', f ->> 'mixed', f ->> 'd_r')), 0::bigint, w || ': (a) restricted entry, the mixed one and (c) the restricted draft are invisible');
    return next is(tests.cc_count(tests.cc_u(f, w), format($q$select count(*) from public.journal_lines where entry_id in (%L, %L)$q$,
        f ->> 'restr', f ->> 'mixed')), 0::bigint, w || ': no line of a restricted entry, not even the cash / sales lines of the mixed one');
    return next is(tests.cc_count(tests.cc_u(f, w), format($q$select count(*) from public.journal_entries where id in (%L, %L)$q$,
        f ->> 'plain', f ->> 'd_p')), 2::bigint, w || ': (b) the unrestricted entry and draft are visible');
    return next is(tests.cc_count(tests.cc_u(f, w), format($q$select count(*) from public.journal_lines where company_id = %L and (debit = 61234.5 or credit = 61234.5)$q$, c)),
      0::bigint, w || ': the restricted amount is nowhere');
  end loop;
  -- no books at all for the cashier, the storekeeper and the other company
  foreach w in array array['cashier', 'store', 'other'] loop
    v_n := tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.journal_entries where company_id = %L', c))
         + tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.journal_lines where company_id = %L', c));
    return next is(v_n, 0::bigint, w || ' reads nothing of company A');
  end loop;
  -- granting the permission back opens the books to the branch manager again
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', true);
  return next is(tests.cc_count(tests.cc_u(f, 'bm'), format('select count(*) from public.journal_entries where company_id = %L', c)), v_all_e, 'granted back: the branch manager reads every entry');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ 05 (d) an entry that becomes restricted when a key is re-mapped
create or replace function tests.test_cc_05_remap_restricts_afterwards()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid;
begin
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_lines where entry_id = %L$q$, f ->> 'remap')), 2::bigint,
    'before the re-map the restricted caller reads both lines of the 5119 entry');
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.account_mapping_set(c, 'cogs', (f ->> 'a5119')::uuid);
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_lines where entry_id = %L$q$, f ->> 'remap')), 0::bigint,
    'after cogs is mapped to 5119 the entry is restricted: no line');
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, f ->> 'remap')), 0::bigint, 'and no header');
  return next is(tests.cc_count(tests.cc_u(f, 'acc'), format($q$select count(*) from public.journal_lines where entry_id = %L$q$, f ->> 'remap')), 2::bigint,
    'the accountant still reads it');
end $$;

-- ------------------------------------------------------------------ 06 drafts: JSON lines, form-proof account ids and keys
create or replace function tests.test_cc_06_draft_json_forms()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_d uuid := (f ->> 'd_p')::uuid; v_id text := (f ->> 'cogs'); v_form text;
  v_variants text[];
begin
  v_variants := array[upper(v_id), '{' || v_id || '}', replace(v_id, '-', ''), '{' || upper(replace(v_id, '-', '')) || '}'];
  foreach v_form in array v_variants loop
    update public.journal_entries set draft_lines = jsonb_build_array(
      jsonb_build_object('account_id', (f ->> 'cash'), 'debit', 9), jsonb_build_object('account_id', v_form, 'credit', 9)) where id = v_d;
    return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint,
      'a draft naming the cogs account as ' || v_form || ' is restricted');
    return next is(tests.cc_count(tests.cc_u(f, 'acc'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'the accountant reads it');
  end loop;
  update public.journal_entries set draft_lines = jsonb_build_array(
    jsonb_build_object('account_id', (f ->> 'cash'), 'debit', 9), jsonb_build_object('account_key', 'cogs', 'credit', 9)) where id = v_d;
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint, 'an account_key line of a cost key');
  update public.journal_entries set draft_lines = jsonb_build_array(
    jsonb_build_object('account_id', (f ->> 'cash'), 'debit', 9), jsonb_build_object('account_key', 'rounding', 'credit', 9)) where id = v_d;
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'an account_key line of another key is not restricted');
  -- the key rule follows the mapping: rounding re-mapped to a flagged account
  update public.account_mappings set account_id = (f ->> 'cogs')::uuid where company_id = c and key = 'rounding' and branch_id is null;
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint, 'a key mapped to a cost-sensitive account is restricted');
  update public.journal_entries set draft_lines = null where id = v_d;
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'a draft without lines is not restricted');
  update public.journal_entries set draft_lines = '{"not":"an array"}'::jsonb where id = v_d;
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'a malformed draft_lines value does not raise');
end $$;

-- ------------------------------------------------------------------ 07 general ledger
create or replace function tests.test_cc_07_general_ledger()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; v_flt text; r jsonb; k text;
begin
  v_flt := format($q$jsonb_build_object('account_id', %L, 'from', %L, 'to', %L)$q$, f ->> 'cash', tests.cc_year('jan1'), tests.cc_year('dec31'));
  -- cash 1111: plain +200, 5119 entry -31 (both Jan 1), mixed +100 (Dec 31, restricted); drafts are no posted line
  r := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.report_general_ledger(%L, %s)', c, v_flt));
  return next is(r -> 'closing_balance', '269'::jsonb, 'owner: cash closes at 200 - 31 + 100');
  return next is(jsonb_array_length(r -> 'rows'), 3, 'owner: three lines');
  return next ok(not (r ? 'restricted_lines_omitted'), 'owner: no omission key');
  r := tests.cc_rpc(tests.cc_u(f, 'acc'), format('select public.report_general_ledger(%L, %s)', c, v_flt));
  return next is(r -> 'closing_balance', '269'::jsonb, 'accountant: the same');
  foreach k in array array['ext', 'bm'] loop
    r := tests.cc_rpc(tests.cc_u(f, k), format('select public.report_general_ledger(%L, %s)', c, v_flt));
    return next is(r -> 'closing_balance', '169'::jsonb, k || ': the running balance is computed from the visible lines only (200 - 31)');
    return next is(jsonb_array_length(r -> 'rows'), 2, k || ': the lines of the restricted entry are omitted');
    return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, k || ': restricted_lines_omitted is true');
    return next is(r -> 'totals', jsonb_build_object('opening', 0, 'debit', 200, 'credit', 31, 'closing', 169), k || ': totals from visible lines');
    return next ok(position('61234.5' in r::text) = 0, k || ': the restricted amount is not in the result');
  end loop;
  -- the balance brought forward is from visible lines too: from Dec 1 puts both Jan 1 entries before the window
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'from', %L, 'to', %L))$q$,
         c, f ->> 'cash', make_date(extract(year from tests.jv_today())::int, 12, 1), tests.cc_year('dec31')));
  return next is(r -> 'opening_balance', '169'::jsonb, 'opening balance brought forward from visible lines only');
  return next is(jsonb_array_length(r -> 'rows'), 0, 'no visible line in December');
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, 'omission is reported when the hidden line lies in the window');
  -- an account with no restricted entry: nothing omitted, no key
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'from', %L, 'to', %L))$q$,
         c, f ->> 'a5119', tests.cc_year('jan1'), tests.cc_year('dec31')));
  return next is(jsonb_array_length(r -> 'rows'), 1, 'ext: 5119 (before the re-map) is served');
  return next ok(not (r ? 'restricted_lines_omitted'), 'and carries no omission key');
  -- the cost-sensitive accounts themselves are refused
  foreach k in array array['cogs', 'inv'] loop
    return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, f ->> k)),
      tests.cc_restricted_err(), 'ext: ' || k || ' is refused with cost_restricted');
  end loop;
  foreach k in array array['1142', '5113', '5114'] loop
    return next is(tests.cc_err(tests.cc_u(f, 'bm'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c,
        (select id from public.accounts where company_id = c and code = k))), tests.cc_restricted_err(), 'bm: ' || k || ' is refused');
  end loop;
  -- a group: the lines of restricted entries are omitted (the cost-sensitive accounts under it are never listed)
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'from', %L, 'to', %L))$q$,
         c, (select id from public.accounts where company_id = c and code = '511'), tests.cc_year('jan1'), tests.cc_year('dec31')));
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, 'group 511: omission reported');
  return next is((select string_agg(x ->> 'account_code', ',') from jsonb_array_elements(r -> 'rows') x), '5119', 'group 511: only the 5119 line is listed');
  r := tests.cc_rpc(tests.cc_u(f, 'owner'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, f ->> 'cogs'));
  return next ok(r ? 'rows', 'the owner reads the cogs ledger');
  -- permission errors are unchanged
  return next is(tests.cc_err(tests.cc_u(f, 'cashier'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, f ->> 'cash')),
    jsonb_build_object('message', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'reports.profit.view')), 'cashier: the usual permission error');
  return next is(tests.cc_err(tests.cc_u(f, 'other'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, f ->> 'cash')) ->> 'message',
    'NOT_A_MEMBER', 'other company: NOT_A_MEMBER');
end $$;

-- ------------------------------------------------------------------ 08 the three statements
create or replace function tests.test_cc_08_statements()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; k text; w text; v_flt text; r jsonb;
begin
  v_flt := format($q$jsonb_build_object('from', %L, 'to', %L, 'as_of', %L)$q$, tests.cc_year('jan1'), tests.cc_year('dec31'), tests.cc_year('dec31'));
  foreach k in array array['report_trial_balance', 'report_income_statement', 'report_balance_sheet'] loop
    foreach w in array array['owner', 'acc'] loop
      r := tests.cc_rpc(tests.cc_u(f, w), format('select public.%s(%L, %s)', k, c, v_flt));
      return next ok(r ? 'rows', w || ': ' || k || ' is served');
    end loop;
    foreach w in array array['ext', 'bm'] loop
      return next is(tests.cc_err(tests.cc_u(f, w), format('select public.%s(%L, %s)', k, c, v_flt)), tests.cc_restricted_err(),
        w || ': ' || k || ' is refused with cost_restricted');
    end loop;
    return next is(tests.cc_err(tests.cc_u(f, 'cashier'), format('select public.%s(%L, %s)', k, c, v_flt)) -> 'detail' ->> 'permission', 'reports.profit.view', 'cashier: the usual error');
    return next is(tests.cc_err(tests.cc_u(f, 'other'), format('select public.%s(%L, %s)', k, c, v_flt)) ->> 'message', 'NOT_A_MEMBER', 'other company: NOT_A_MEMBER');
  end loop;
  -- scope: a range that holds no restricted line is served unchanged (the restricted entries are dated Dec 31)
  v_flt := format($q$jsonb_build_object('from', %L, 'to', %L, 'as_of', %L)$q$, tests.cc_year('jan1'), tests.cc_year('dec31') - 1, tests.cc_year('dec31') - 1);
  foreach k in array array['report_trial_balance', 'report_income_statement', 'report_balance_sheet'] loop
    return next is(tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.%s(%L, %s)', k, c, v_flt)),
                   tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.%s(%L, %s)', k, c, v_flt)),
                   'ext: ' || k || ' up to Dec 30 equals the owner''s (no restricted line in scope)');
  end loop;
  -- the window itself holds restricted lines
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.report_trial_balance(%L, jsonb_build_object('from', %L, 'to', %L))$q$,
      c, tests.cc_year('dec31'), tests.cc_year('dec31'))), tests.cc_restricted_err(), 'a one-day window on Dec 31 is refused');
end $$;

-- ------------------------------------------------------------------ 09 statements: no cost lines, cross-branch entries
create or replace function tests.test_cc_09_statement_scope()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; k text; r jsonb;
  g jsonb := tests.cc_new(); gc uuid := (g ->> 'c')::uuid; v_g2 uuid; v_flt text;
begin
  v_g2 := tests.jv_branch(gc, 'B2');
  -- a company with no cost line: all three are served to the restricted caller, equal to the owner's
  v_flt := format($q$jsonb_build_object('from', %L, 'to', %L, 'as_of', %L)$q$, tests.cc_year('jan1'), tests.cc_year('dec31'), tests.cc_year('dec31'));
  foreach k in array array['report_trial_balance', 'report_income_statement', 'report_balance_sheet'] loop
    return next is(tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.%s(%L, %s)', k, c, v_flt)),
                   tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.%s(%L, %s)', k, c, v_flt)),
                   k || ': a company without cost lines is served to the restricted caller');
  end loop;
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'from', %L, 'to', %L))$q$,
         c, f ->> 'cash', tests.cc_year('jan1'), tests.cc_year('dec31')));
  return next ok(not (r ? 'restricted_lines_omitted') and jsonb_array_length(r -> 'rows') = 1, 'and so is its ledger, with no omission');
  -- a restricted entry whose cost line is in B1 and whose other line is in B2 (the engine adds the inter-branch lines): the B2 lines of
  -- that entry are restricted too, or the 1155 line would give the cost away
  perform tests.jv_post(gc, jsonb_build_array(tests.jv_line(tests.acc_id(gc, 'inventory'), 'debit', 5000),
                          tests.jv_line(tests.acc_id(gc, 'sales'), 'credit', 5000, jsonb_build_object('branch_id', v_g2))), tests.cc_year('dec31'));
  return next is(tests.cc_err(tests.cc_u(g, 'ext'), format($q$select public.report_trial_balance(%L, jsonb_build_object('from', %L, 'to', %L, 'branch_ids', jsonb_build_array(%L)))$q$,
      gc, tests.cc_year('jan1'), tests.cc_year('dec31'), v_g2)), tests.cc_restricted_err(), 'B2 only: the lines of an entry with a cost line in B1 are restricted too');
  return next ok(tests.cc_err(tests.cc_u(g, 'ext'), format($q$select public.report_trial_balance(%L, jsonb_build_object('from', %L, 'to', %L, 'branch_ids', jsonb_build_array(%L)))$q$,
      gc, tests.cc_year('jan1'), tests.cc_year('jan1'), v_g2)) is null, 'B2 over a range before the entry: served');
end $$;

-- ------------------------------------------------------------------ 10 cash, tax, fx and inter-branch reports
create or replace function tests.test_cc_10_other_reports()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_b2 uuid := tests.jv_branch(c, 'B2'); r jsonb; ro jsonb;
  v_flt text := format($q$jsonb_build_object('from', %L, 'to', %L, 'as_of', %L)$q$, tests.cc_year('jan1'), tests.cc_year('dec31'), tests.cc_year('dec31'));
begin
  -- one restricted entry with a cash line, a tax_output line, an fx_gain line and (the inventory credit in B2) an inter-branch pair
  perform tests.jv_post(c, jsonb_build_array(
    tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 115), tests.jv_line(tests.acc_id(c, 'sales'), 'credit', 90),
    tests.jv_line(tests.acc_id(c, 'tax_output'), 'credit', 15), tests.jv_line(tests.acc_id(c, 'fx_gain'), 'credit', 10),
    tests.jv_line(tests.acc_id(c, 'cogs'), 'debit', 61234.5),
    tests.jv_line(tests.acc_id(c, 'inventory'), 'credit', 61234.5, jsonb_build_object('branch_id', v_b2))), tests.cc_year('jan1'));
  -- and one unrestricted entry with the same kinds of line, so the reports have something visible
  perform tests.jv_post(c, jsonb_build_array(
    tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 23), tests.jv_line(tests.acc_id(c, 'tax_output'), 'credit', 3),
    tests.jv_line(tests.acc_id(c, 'fx_gain'), 'credit', 2), tests.jv_line(tests.acc_id(c, 'sales'), 'credit', 18)), tests.cc_year('jan1'));
  -- cash movement (plus the fixture's plain 200)
  ro := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.report_cash_movement(%L, %s)', c, v_flt));
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_cash_movement(%L, %s)', c, v_flt));
  return next is((ro -> 'totals' ->> 'in')::numeric, 338::numeric, 'cash movement, owner: 200 + 115 + 23 received');
  return next is((r -> 'totals' ->> 'in')::numeric, 223::numeric, 'cash movement, ext: the restricted entry''s cash line is omitted (200 + 23)');
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, 'cash movement, ext: flagged');
  return next ok(not (ro ? 'restricted_lines_omitted'), 'cash movement, owner: no key');
  -- tax
  ro := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.report_tax(%L, %s)', c, v_flt));
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_tax(%L, %s)', c, v_flt));
  return next is((ro -> 'totals' ->> 'output')::numeric, 18::numeric, 'tax, owner: 15 + 3');
  return next is((r -> 'totals' ->> 'output')::numeric, 3::numeric, 'tax, ext: only the unrestricted entry''s 3');
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, 'tax, ext: flagged');
  -- fx
  ro := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.report_fx_differences(%L, %s)', c, v_flt));
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_fx_differences(%L, %s)', c, v_flt));
  return next is((ro -> 'totals' ->> 'fx_gain')::numeric, 12::numeric, 'fx, owner: 10 + 2');
  return next is((r -> 'totals' ->> 'fx_gain')::numeric, 2::numeric, 'fx, ext: 2');
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, 'fx, ext: flagged');
  -- inter-branch: the restricted entry's 1155 lines (the amount moved between B1 and B2 is the cost) are omitted
  ro := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.report_interbranch(%L, %s)', c, v_flt));
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_interbranch(%L, %s)', c, v_flt));
  return next is(jsonb_array_length(ro -> 'rows'), 2, 'interbranch, owner: both directions of B1 / B2');
  return next is(jsonb_array_length(r -> 'rows'), 0, 'interbranch, ext: nothing of the restricted entry');
  return next is(r -> 'restricted_lines_omitted', 'true'::jsonb, 'interbranch, ext: flagged');
  return next ok(position('61234.5' in r::text) = 0
                 and position('61234.5' in tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_cash_movement(%L, %s)', c, v_flt))::text) = 0,
    'the restricted amount is in no result');
  -- a company without a restricted entry: no key anywhere, results unchanged
  f := tests.cc_new(false); c := (f ->> 'c')::uuid;
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_cash_movement(%L, %s)', c, v_flt));
  return next ok(not (r ? 'restricted_lines_omitted'), 'cash movement without restricted entries: no key');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_interbranch(%L, %s)', c, v_flt));
  return next ok(not (r ? 'restricted_lines_omitted'), 'interbranch without restricted entries: no key');
  -- the usual errors
  return next is(tests.cc_err(tests.cc_u(f, 'cashier'), format('select public.report_cash_movement(%L, %s)', c, v_flt)) -> 'detail' ->> 'permission', 'reports.profit.view', 'cashier: the usual error');
end $$;

-- ------------------------------------------------------------------ 11 journal_reverse, and the manual-draft rules (rule 7)
create or replace function tests.test_cc_11_reverse_and_manual()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_b uuid := (f ->> 'b')::uuid;
  v_man uuid; v_man_p uuid; v_d uuid; v_p jsonb; v_n int;
begin
  -- an accountant (holds the permission) posts a manual entry on 5111 and one on cash / sales
  perform tests.set_claims(tests.cc_u(f, 'acc'));
  v_man := (public.journal_post(c, (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
              'lines', jsonb_build_array(tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 8888), tests.jv_line(tests.acc_id(c, 'cogs'), 'credit', 8888)))) ->> 'id')::uuid) ->> 'id')::uuid;
  v_man_p := (public.journal_post(c, (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
              'lines', jsonb_build_array(tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 66), tests.jv_line(tests.acc_id(c, 'sales'), 'credit', 66)))) ->> 'id')::uuid) ->> 'id')::uuid;
  perform tests.as_postgres();
  -- the external accountant (journal.post, no cost permission) cannot reverse the restricted one
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_reverse(%L, %L, 'خطأ')$q$, c, v_man)), tests.cc_restricted_err(),
    'journal_reverse of a restricted entry: cost_restricted');
  select count(*) into v_n from public.journal_entries where company_id = c and reversal_of = v_man;
  return next is(v_n, 0, 'nothing was reversed');
  return next is((select status from public.journal_entries where id = v_man), 'posted', 'the entry is still posted');
  -- the unrestricted one reverses and returns what it always returned (no amounts)
  v_p := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.journal_reverse(%L, %L, 'خطأ')$q$, c, v_man_p));
  return next is((select array_agg(k order by k) from jsonb_object_keys(v_p) k), array['id', 'number', 'reversal_of', 'status'], 'the reverse result keeps its shape (no lines, no amounts)');
  -- a holder of the permission reverses the restricted one
  v_p := tests.cc_rpc(tests.cc_u(f, 'acc'), format($q$select public.journal_reverse(%L, %L, 'خطأ')$q$, c, v_man));
  return next is(v_p ->> 'status', 'posted', 'the accountant reverses it (the reversal entry is posted)');
  -- rule 7: the restricted caller may SAVE and POST a manual draft with a line on 5111 (existing permissions) ...
  perform tests.set_claims(tests.cc_u(f, 'ext'));
  v_d := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
            'lines', jsonb_build_array(tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 4444), tests.jv_line(tests.acc_id(c, 'cogs'), 'credit', 4444)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next ok(v_d is not null, 'the restricted caller saved a draft with a line on 5111');
  -- ... but rules 3 / 4 apply uniformly: he cannot read his own draft
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint, 'he cannot open his own restricted draft');
  v_p := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.journal_post(%L, %L)$q$, c, v_d));
  return next is(v_p ->> 'status', 'posted', 'he can post it by id (what journal_save_draft returned)');
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint, 'and the posted entry is invisible to him');
  return next is(tests.cc_count(tests.cc_u(f, 'acc'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'the accountant reads it');
  return next is((select array_agg(k order by k) from jsonb_object_keys(v_p) k), array['id', 'number', 'status', 'warnings'], 'journal_post returns no line and no amount');
end $$;

-- ------------------------------------------------------------------ 12 the audit log
create or replace function tests.test_cc_12_audit_list()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; r_o jsonb; r_e jsonb; r_a jsonb; v_cnt int; v_d uuid := (f ->> 'd_r')::uuid;
  v_all text := '{"limit":200}'; v_one text; v_sql text;
begin
  r_o := tests.cc_rpc(tests.cc_u(f, 'owner'), format('select public.audit_log_list(%L, %L)', c, v_all));
  r_e := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.audit_log_list(%L, %L)', c, v_all));
  r_a := tests.cc_rpc(tests.cc_u(f, 'acc'), format('select public.audit_log_list(%L, %L)', c, v_all));
  return next ok(position('61234.5' in r_o::text) > 0 and position('7777' in r_o::text) > 0, 'the owner''s audit list carries the restricted amounts (precondition)');
  return next is(r_a, r_o, 'the accountant (holds the permission) gets the same list');
  return next ok(position('61234.5' in r_e::text) = 0, 'ext: the amount of the restricted posted entry is nowhere in the audit list');
  return next ok(position('7777' in r_e::text) = 0, 'ext: nor the amount of the restricted draft');
  -- what stays: the unrestricted entry's lines and every other table
  return next is((select count(*)::int from jsonb_array_elements(r_e -> 'items') i
                   where i ->> 'table_name' = 'journal_lines' and i -> 'new_data' ->> 'entry_id' = f ->> 'plain'), 2,
    'ext: the two audit rows of the unrestricted entry''s lines remain');
  return next ok((select count(*) from jsonb_array_elements(r_e -> 'items') i where i ->> 'table_name' = 'accounts') > 0, 'ext: other tables are listed');
  return next is((select count(*)::int from jsonb_array_elements(r_e -> 'items') i
                   where i ->> 'table_name' in ('journal_entries', 'journal_lines')
                     and coalesce(i ->> 'record_id', '') in (f ->> 'restr', f ->> 'mixed', f ->> 'd_r')), 0, 'ext: no row of a restricted entry (header, post event)');
  return next is((select count(*)::int from jsonb_array_elements(r_e -> 'items') i
                   where i ->> 'table_name' = 'journal_lines' and i -> 'new_data' ->> 'entry_id' in (f ->> 'restr', f ->> 'mixed')), 0, 'ext: no line row of a restricted entry');
  -- the post event of the restricted entry (audit_event 'post', total = the amount) exists and is what the restricted caller does not get
  return next ok((select count(*) from jsonb_array_elements(r_o -> 'items') i where i ->> 'action' = 'post' and i ->> 'record_id' = f ->> 'restr') = 1
                 and (select count(*) from jsonb_array_elements(r_e -> 'items') i where i ->> 'action' = 'post' and i ->> 'record_id' = f ->> 'restr') = 0,
    'the post event (total = the amount) of the restricted entry: the owner sees it, ext does not');
  -- history: a draft that held a cost line and was edited to drop it keeps its old audit rows hidden
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.journal_save_draft(c, jsonb_build_object('id', v_d, 'branch_id', f ->> 'b', 'entry_date', tests.cc_year('dec31')::text,
            'lines', jsonb_build_array(tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 1), tests.jv_line(tests.acc_id(c, 'sales'), 'credit', 1))));
  perform tests.as_postgres();
  r_e := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.audit_log_list(%L, %L)', c, v_all));
  return next ok(position('7777' in r_e::text) = 0, 'after the draft dropped its cost line, the audit rows that held 7777 stay hidden');
  return next ok(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)) = 1, 'while the draft itself is now readable (no cost line)');
  -- paging: the cursor walks the filtered list without a gap or a repeat
  v_one := '{"table_name":"journal_lines","limit":200}';
  r_e := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.audit_log_list(%L, %L)', c, '{"table_name":"journal_lines","limit":3}'));
  v_cnt := 0;
  loop
    v_cnt := v_cnt + jsonb_array_length(r_e -> 'items');
    exit when jsonb_typeof(r_e -> 'next_cursor') = 'null';
    r_e := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.audit_log_list(%L, %L)', c,
             jsonb_build_object('table_name', 'journal_lines', 'limit', 3, 'cursor', r_e -> 'next_cursor')::text));
  end loop;
  return next is(v_cnt, jsonb_array_length(tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.audit_log_list(%L, %L)', c, v_one)) -> 'items'),
    'paging yields the same rows as one page');
  -- (d) re-mapped later: the entry's rows disappear from the restricted caller's list as soon as it becomes restricted
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.account_mapping_set(c, 'cogs', (f ->> 'a5119')::uuid);
  perform tests.as_postgres();
  r_e := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.audit_log_list(%L, %L)', c, v_all));
  return next is((select count(*)::int from jsonb_array_elements(r_e -> 'items') i where i -> 'new_data' ->> 'entry_id' = f ->> 'remap'), 0,
    'the 5119 entry''s audit rows are hidden once cogs is mapped to 5119');
  -- usual errors
  return next is(tests.cc_err(tests.cc_u(f, 'bm'), format('select public.audit_log_list(%L, %L)', c, v_all)) -> 'detail' ->> 'permission', 'audit.view', 'bm: no audit.view, the usual error');
  return next is(tests.cc_err(tests.cc_u(f, 'other'), format('select public.audit_log_list(%L, %L)', c, v_all)) ->> 'message', 'NOT_A_MEMBER', 'other company: NOT_A_MEMBER');
end $$;

-- ------------------------------------------------------------------ 13 the policy helper is the only new thing API roles can run
create or replace function tests.test_cc_13_grants()
returns setof text language plpgsql as $$
begin
  return next ok(has_function_privilege('authenticated', 'private.entry_cost_restricted(uuid, uuid, jsonb)', 'execute'), 'authenticated can execute the policy helper');
  return next ok(not has_function_privilege('anon', 'private.entry_cost_restricted(uuid, uuid, jsonb)', 'execute'), 'anon cannot');
  return next ok(not has_function_privilege('authenticated', 'private.report_scope_restricted(uuid, uuid[], date, date, uuid[], text[], boolean)', 'execute'),
    'authenticated cannot execute the report helper (only the policies need a grant)');
  return next is((select count(*)::int from pg_policies where schemaname = 'public' and tablename in ('journal_entries', 'journal_lines')
                   and qual like '%has_permission%' and qual like '%can_access_branch%' and qual like '%inventory.cost.view%' and qual like '%entry_cost_restricted%'),
    2, 'both policies keep the branch scope and the permission and add the cost rule');
end $$;

-- ------------------------------------------------------------------ 14 backfill: template rows + mapping targets, idempotent, silent
create or replace function tests.test_cc_14_backfill()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_x uuid; v_y uuid; v_rows int; v_audit bigint; v_audit2 bigint; v_flagged text;
begin
  -- a company as it was before the migration: nothing flagged; cogs was mapped to a custom account, inventory_loss at a branch
  perform tests.as_postgres();
  alter table public.accounts disable trigger audit_accounts;
  update public.accounts set is_cost_sensitive = false where company_id = c;
  alter table public.accounts enable trigger audit_accounts;
  v_x := (select id from public.accounts where company_id = c and code = '5112');
  v_y := (select id from public.accounts where company_id = c and code = '5222');
  update public.account_mappings set account_id = v_x where company_id = c and key = 'cogs' and branch_id is null;
  insert into public.account_mappings (company_id, branch_id, key, account_id) values (c, (f ->> 'b')::uuid, 'inventory_loss', v_y);
  select count(*) into v_audit from audit.log where company_id = c;
  alter table public.accounts disable trigger audit_accounts;
  -- ==== BEGIN BACKFILL T003-CC ====
  update public.accounts a
     set is_cost_sensitive = true
   where not a.is_cost_sensitive
     and (a.system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')
          or exists (select 1 from public.account_mappings m
                      where m.company_id = a.company_id and m.account_id = a.id
                        and m.key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')));
  -- ==== END BACKFILL T003-CC ====
  get diagnostics v_rows = row_count;
  alter table public.accounts enable trigger audit_accounts;
  select string_agg(code, ',' order by code) into v_flagged from public.accounts where company_id = c and is_cost_sensitive;
  return next is(v_flagged, '1141,1142,5111,5112,5113,5114,5222', 'template rows of the five keys + every mapping target (company and branch level)');
  return next is(v_rows, 7, 'seven rows updated');
  select count(*) into v_audit2 from audit.log where company_id = c;
  return next is(v_audit2, v_audit, 'the backfill wrote no audit row');
  -- re-run: nothing
  -- ==== BEGIN BACKFILL T003-CC ====
  update public.accounts a
     set is_cost_sensitive = true
   where not a.is_cost_sensitive
     and (a.system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')
          or exists (select 1 from public.account_mappings m
                      where m.company_id = a.company_id and m.account_id = a.id
                        and m.key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')));
  -- ==== END BACKFILL T003-CC ====
  get diagnostics v_rows = row_count;
  return next is(v_rows, 0, 're-run: UPDATE 0');
  select count(*) into v_audit2 from audit.log where company_id = c;
  return next is(v_audit2, v_audit, 'and no audit row');
end $$;
