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
-- The restricted amount 61234.5 and the draft amount 7777.31 never appear anywhere a restricted caller can read.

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
    -- (c) a restricted draft (manual, on 5111 which is no control account), 7777.31
    v_d_r := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('dec31')::text, 'description', 'مسودة تكلفة',
                'lines', jsonb_build_array(tests.jv_line(v_cashacc, 'debit', 7777.31), tests.jv_line(v_cogs, 'credit', 7777.31)))) ->> 'id')::uuid;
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
  return next is((select string_agg(activity_type || ':' || code, ',' order by activity_type collate "C", code collate "C")
                    from private.coa_templates where is_cost_sensitive),
    'supermarket:1141,supermarket:1142,supermarket:1143,supermarket:1144,supermarket:1156,supermarket:5111,supermarket:5113,supermarket:5114,supermarket:5120,supermarket:5121,supermarket:5122,supermarket:5123,supermarket:5124,supermarket:5125,supermarket:5126,supermarket:5127,supermarket:5128,supermarket:5129,wholesale:1141,wholesale:1142,wholesale:1143,wholesale:1144,wholesale:1156,wholesale:5111,wholesale:5113,wholesale:5114,wholesale:5120,wholesale:5121,wholesale:5122,wholesale:5123,wholesale:5124,wholesale:5125,wholesale:5126,wholesale:5127,wholesale:5128,wholesale:5129',
    'the template carries the flag on exactly the rows of the five keys, 1143, 1144, 1156 and the ten of import expenses, in both charts');
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    v_c := (tests.acc_new_company('cc1' || v_act || '@x.test', v_act) ->> 'company')::uuid;
    return next is((select string_agg(code, ',' order by code collate "C") from public.accounts where company_id = v_c and is_cost_sensitive),
      '1141,1142,1143,1144,1156,5111,5113,5114,5120,5121,5122,5123,5124,5125,5126,5127,5128,5129', v_act || ': onboarding flags 1141, 1142, 1143, 1144, 1156, 5111, 5113, 5114, 5120 .. 5129 and nothing else');
    return next is((select string_agg(system_key, ',' order by system_key collate "C") from public.accounts where company_id = v_c and is_cost_sensitive),
      'cogs,goods_in_transit,inventory,inventory_adjust,inventory_loss,inventory_undelivered,purchases_in_transit,supplier_claims', v_act || ': they are the accounts of the five keys, 1143 (T012), 1144 and 1156 (T013)');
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
  v_b := (public.account_upsert(c, jsonb_build_object('code', '5116', 'name_ar', 'مصروف فرع', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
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
  return next is((ro -> 'totals' ->> 'output')::numeric, 18::numeric, 'tax, owner: 15 + 3');
  -- R24: a tax report is never silently incomplete: refused when a line of a restricted entry would be omitted
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.report_tax(%L, %s)', c, v_flt)), tests.cc_restricted_err(),
    'tax, ext: refused with cost_restricted (a restricted entry holds a tax line)');
  return next is(tests.cc_err(tests.cc_u(f, 'bm'), format('select public.report_tax(%L, %s)', c, v_flt)), tests.cc_restricted_err(), 'tax, bm: refused too');
  return next ok(tests.cc_err(tests.cc_u(f, 'acc'), format('select public.report_tax(%L, %s)', c, v_flt)) is null, 'tax, accountant: served');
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
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.report_tax(%L, %s)', c, v_flt));
  return next ok(r ? 'rows' and not (r ? 'restricted_lines_omitted'), 'tax without restricted entries: served, no key');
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
  return next is((select array_agg(k order by k collate "C") from jsonb_object_keys(v_p) k), array['id', 'number', 'reversal_of', 'status'], 'the reverse result keeps its shape (no lines, no amounts)');
  -- a holder of the permission reverses the restricted one
  v_p := tests.cc_rpc(tests.cc_u(f, 'acc'), format($q$select public.journal_reverse(%L, %L, 'خطأ')$q$, c, v_man));
  return next is(v_p ->> 'status', 'posted', 'the accountant reverses it (the reversal entry is posted)');
  -- rule 7: the restricted caller may SAVE and POST a manual draft with a line on 5111 (existing permissions) ...
  perform tests.set_claims(tests.cc_u(f, 'ext'));
  v_d := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
            'lines', jsonb_build_array(tests.jv_line(tests.acc_id(c, 'cash'), 'debit', 4444), tests.jv_line(tests.acc_id(c, 'cogs'), 'credit', 4444)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next ok(v_d is not null, 'the restricted caller saved a draft with a line on 5111');
  -- R22: the creator reads his own restricted DRAFT (rule 4 applies once it is posted)
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'he reads his own restricted draft');
  return next is(tests.cc_count(tests.cc_u(f, 'bm'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint, 'another restricted reader does not');
  v_p := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.journal_post(%L, %L)$q$, c, v_d));
  return next is(v_p ->> 'status', 'posted', 'he can post it by id (what journal_save_draft returned)');
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 0::bigint, 'and once posted the entry is invisible to him');
  return next is(tests.cc_count(tests.cc_u(f, 'acc'), format($q$select count(*) from public.journal_entries where id = %L$q$, v_d)), 1::bigint, 'the accountant reads it');
  return next is((select array_agg(k order by k collate "C") from jsonb_object_keys(v_p) k), array['id', 'number', 'status', 'warnings'], 'journal_post returns no line and no amount');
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
  return next ok(position('61234.5' in r_o::text) > 0 and position('7777.31' in r_o::text) > 0, 'the owner''s audit list carries the restricted amounts (precondition)');
  return next is(r_a, r_o, 'the accountant (holds the permission) gets the same list');
  return next ok(position('61234.5' in r_e::text) = 0, 'ext: the amount of the restricted posted entry is nowhere in the audit list');
  return next ok(position('7777.31' in r_e::text) = 0, 'ext: nor the amount of the restricted draft');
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
  return next ok(position('7777.31' in r_e::text) = 0, 'after the draft dropped its cost line, the audit rows that held 7777 stay hidden');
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
  return next ok(has_function_privilege('authenticated', 'private.opening_cost_restricted(uuid)', 'execute'), 'authenticated can execute the opening-batches policy helper');
  return next ok(not has_function_privilege('anon', 'private.opening_cost_restricted(uuid)', 'execute'), 'anon cannot');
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
  select string_agg(code, ',' order by code collate "C") into v_flagged from public.accounts where company_id = c and is_cost_sensitive;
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

-- ================================================================== fix round 1 (rulings R21, R22, R23, R24; review minors)

-- the codes flagged for one company in one text, "row:field:code,..." of {errors:[...]} (see tests.ob_errs); a refusal as {message, detail}
create or replace function tests.cc_opening_cast()   -- a restricted import: batch 1 holds a row on 5111 (cogs), batch 2 a plain cash row
returns jsonb language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_imp uuid := gen_random_uuid();
begin
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.opening_balances_apply(c, tests.obb(v_imp, 1, 2, jsonb_build_array(tests.ob_row('5111', 'debit', 98765))));
  perform public.opening_balances_apply(c, tests.obb(v_imp, 2, 2, jsonb_build_array(tests.ob_row('1111', 'debit', 1000))));
  perform tests.as_postgres();
  return f || jsonb_build_object('imp', v_imp);
end $$;

-- ------------------------------------------------------------------ 15 opening balances: R21 (a) goods in transit, (b) restricted callers
create or replace function tests.test_cc_15_opening_system_account_and_rows()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_git uuid; v_cust uuid; r jsonb; v_n bigint; k text;
begin
  -- (a) for everyone: goods_in_transit (1142, and any account the key is mapped to) is no opening row
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  return next is(tests.ob_errs(tests.ob_validate(c, jsonb_build_array(tests.ob_row('1142', 'debit', 50)))), '1:account:system_account',
    'owner: a row on 1142 (system key goods_in_transit) is refused, array form');
  return next is(tests.ob_errs(tests.ob_validate(c, tests.obb(gen_random_uuid(), 1, 1, jsonb_build_array(tests.ob_row('1142', 'debit', 50))))), '1:account:system_account',
    'owner: and in the batch form');
  v_cust := (public.account_upsert(c, jsonb_build_object('code', '1148', 'name_ar', 'بضاعة بالطريق 2', 'type', 'asset',
              'parent_id', (select id from public.accounts where company_id = c and code = '114'))) ->> 'id')::uuid;
  perform public.account_mapping_set(c, 'goods_in_transit', v_cust, (f ->> 'b')::uuid);
  return next is(tests.ob_errs(tests.ob_validate(c, jsonb_build_array(tests.ob_row('1148', 'debit', 50)))), '1:account:system_account',
    'owner: an account the key is mapped to (branch level) is refused as well');
  return next is(tests.acc_err(format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ob_row('1142', 'debit', 50)))),
    '[{"row":1,"field":"account","code":"system_account"}]'::jsonb, 'apply refuses the same way');
  perform tests.as_postgres();
  select count(*) into v_n from public.journal_entries where company_id = c and source_type = 'opening';
  return next is(v_n, 0::bigint, 'nothing was written');
  -- cogs / loss / adjust stay allowed for a holder of the permission
  perform tests.set_claims(tests.cc_u(f, 'acc'));
  foreach k in array array['5111', '5113', '5114'] loop
    return next is(tests.ob_errs(tests.ob_validate(c, jsonb_build_array(tests.ob_row(k, 'debit', 50)))), '', 'accountant: a row on ' || k || ' is valid');
  end loop;
  perform tests.as_postgres();
  -- (b) a caller without the permission: any cost-sensitive row is a cost_restricted refusal, nothing written
  foreach k in array array['5111', '5113', '5114', '1142'] loop
    return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ob_row(k, 'debit', 50)))),
      tests.cc_restricted_err(), 'ext: validate with a row on ' || k || ' is refused (array)');
  end loop;
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ob_row('5111', 'debit', 50)))),
    tests.cc_restricted_err(), 'ext: apply, array form');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c,
      tests.obb(gen_random_uuid(), 1, 1, jsonb_build_array(tests.ob_row('1111', 'debit', 5), tests.ob_row('5113', 'debit', 50))))),
    tests.cc_restricted_err(), 'ext: apply, batch form, the cost row is the second row');
  select count(*) into v_n from public.journal_entries where company_id = c and source_type = 'opening';
  return next is(v_n, 0::bigint, 'ext: nothing was written');
  select count(*) into v_n from public.opening_import_batches where company_id = c;
  return next is(v_n, 0::bigint, 'and no batch');
  -- and a plain row is valid for him
  return next is(tests.ob_errs(tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.ob_row('1111', 'debit', 50))))), '',
    'ext: a row on the cash box is valid');
end $$;

create or replace function tests.test_cc_16_opening_amounts_through_every_channel()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_opening_cast(); c uuid := (f ->> 'c')::uuid; v_imp uuid := (f ->> 'imp')::uuid; r jsonb; w text; v_n bigint;
  v_plain jsonb := jsonb_build_array(tests.ob_row('1111', 'debit', 7));
begin
  -- precondition: the owner and the accountant (hold the permission) see the batches and the figures
  foreach w in array array['owner', 'acc'] loop
    return next is(tests.cc_count(tests.cc_u(f, w), format('select count(*) from public.opening_import_batches where company_id = %L', c)), 2::bigint, w || ' reads both batches');
  end loop;
  r := tests.cc_rpc(tests.cc_u(f, 'owner'), format($q$select public.audit_log_list(%L, '{"limit":200}')$q$, c));
  return next ok(tests.ad_has_amount(r, array[98765]), 'the owner''s audit list carries the amount (precondition)');
  -- channel 1: the table
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.opening_import_batches where company_id = %L', c)), 0::bigint,
    'ext: no batch row (the unrestricted batch 2 carries the company 3214 balance in its result)');
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.opening_import_batches where company_id = %L and tests.ad_has_amount(result, array[98765, 99765, -99765])$q$, c)), 0::bigint,
    'ext: no result text with the amount');
  -- channel 2: the audit list (batch table rows and the opening_apply events)
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.audit_log_list(%L, '{"limit":200}')$q$, c));
  return next ok(not tests.ad_has_amount(r, array[98765, 99765, -99765]), 'ext: the audit list has neither 98765 nor 99765 (structural: json leaves, not text)');
  return next is((select count(*)::int from jsonb_array_elements(r -> 'items') i where i ->> 'table_name' = 'opening_import_batches' or i ->> 'action' = 'opening_apply'), 0,
    'ext: no opening_import_batches row and no opening_apply event');
  -- channel 3: validate, array and batch forms
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, v_plain)), tests.cc_restricted_err(),
    'ext: validate (array) is refused: the company''s opening data holds a restricted entry');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain))),
    tests.cc_restricted_err(), 'ext: validate (batch) is refused: no opening_balance, no OPENING_NOT_ZERO balance');
  -- channel 4: apply, including a replay of an applied batch
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain))),
    tests.cc_restricted_err(), 'ext: apply is refused');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c, tests.obb(v_imp, 2, 2, jsonb_build_array(tests.ob_row('1111', 'debit', 1000))))),
    tests.cc_restricted_err(), 'ext: a replay of batch 2 is refused too');
  -- undo is the owner's; the guard sits behind the owner check
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_undo(%L, 'x')$q$, c)) -> 'detail' ->> 'permission', 'owner',
    'ext: undo is refused as before (owner only), nothing about amounts');
  -- the owner and the accountant are unaffected
  r := tests.cc_rpc(tests.cc_u(f, 'owner'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain)));
  return next ok((r -> 'import' ->> 'opening_balance') is not null, 'owner: validate answers with opening_balance');
  r := tests.cc_rpc(tests.cc_u(f, 'acc'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain)));
  return next ok((r -> 'import' ->> 'opening_balance') is not null, 'accountant: the same');
  -- the 3214 ledger and the statements for ext: omission and refusal as before
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, tests.acc_id(c, 'opening_balance')));
  return next ok(not tests.ad_has_amount(r, array[98765, 99765, -99765]), 'ext: the 3214 ledger does not carry the amount');
  -- a company with no restricted opening entry is unaffected
  f := tests.cc_new(false); c := (f ->> 'c')::uuid;
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.opening_balances_apply(c, tests.obb(gen_random_uuid(), 1, 1, jsonb_build_array(tests.ob_row('1111', 'debit', 40))));
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.opening_import_batches where company_id = %L', c)), 1::bigint, 'no restricted opening: ext reads the batch');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain)));
  return next ok(r ? 'valid', 'no restricted opening: ext validates as before');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.audit_log_list(%L, '{"limit":200}')$q$, c));
  return next ok((select count(*) from jsonb_array_elements(r -> 'items') i where i ->> 'action' = 'opening_apply') = 1, 'no restricted opening: the opening_apply event is listed');
end $$;

create or replace function tests.test_cc_17_opening_becomes_restricted_after_a_remap()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_imp uuid := gen_random_uuid(); v_5119 uuid; r jsonb;
  v_plain jsonb := jsonb_build_array(tests.ob_row('1111', 'debit', 7));
begin
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_5119 := (public.account_upsert(c, jsonb_build_object('code', '5119', 'name_ar', 'مصروف تشغيل', 'type', 'expense',
              'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  perform public.opening_balances_apply(c, tests.obb(v_imp, 1, 2, jsonb_build_array(tests.ob_row('5119', 'debit', 55555))));
  perform public.opening_balances_apply(c, tests.obb(v_imp, 2, 2, jsonb_build_array(tests.ob_row('1111', 'debit', 1000))));
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.opening_import_batches where company_id = %L', c)), 2::bigint,
    'before the re-map 5119 is an ordinary account: ext reads both batches');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain)));
  return next ok(r ? 'valid', 'and validates');
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.account_mapping_set(c, 'cogs', v_5119);
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.opening_import_batches where company_id = %L', c)), 0::bigint, 'after cogs is mapped to 5119: no batch');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_validate(%L, %L::jsonb)$q$, c, tests.obb(gen_random_uuid(), 1, 1, v_plain))), tests.cc_restricted_err(),
    'validate is refused');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.opening_balances_apply(%L, %L::jsonb)$q$, c, v_plain)), tests.cc_restricted_err(), 'apply is refused');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.audit_log_list(%L, '{"limit":200}')$q$, c));
  return next ok(position('55555' in r::text) = 0 and position('56555' in r::text) = 0, 'the audit list no longer carries the amounts');
  -- across the other RPCs the same re-map restricts: the opening entry's own lines, the 5119 ledger, the statements
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_lines where company_id = %L and (debit = 55555 or credit = 55555)$q$, c)), 0::bigint,
    'journal_lines: the restricted opening line is hidden');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, v_5119)), tests.cc_restricted_err(),
    '5119 ledger refused');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.report_trial_balance(%L, '{}')$q$, c)), tests.cc_restricted_err(), 'trial balance refused');
end $$;

-- ------------------------------------------------------------------ 18 R22: drafts of other members, creators keep their own
create or replace function tests.test_cc_18_restricted_drafts_of_others()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_b uuid := (f ->> 'b')::uuid; v_u uuid; v_bal uuid; v_own uuid; v_plain uuid; v_req uuid := gen_random_uuid();
  v_lines text; r jsonb; v_cash uuid := (f ->> 'cash')::uuid; v_cogs uuid := (f ->> 'cogs')::uuid; v_sales uuid := (f ->> 'sales')::uuid;
  v_dl jsonb;
begin
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  -- an unbalanced restricted draft (Dr 5111 31337 / Cr cash 30000) and a balanced one, both by the owner
  v_u := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
           'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 31337), tests.jv_line(v_cash, 'credit', 30000)))) ->> 'id')::uuid;
  v_bal := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
           'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 4242), tests.jv_line(v_cash, 'credit', 4242)))) ->> 'id')::uuid;
  v_plain := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
           'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 12), tests.jv_line(v_sales, 'credit', 12)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  -- journal_post: no UNBALANCED totals, no posting, for a restricted caller who is not the creator
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.journal_post(%L, %L)', c, v_u)), tests.cc_restricted_err(), 'ext: journal_post of the owner''s unbalanced restricted draft: cost_restricted, not UNBALANCED_ENTRY');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.journal_post(%L, %L)', c, v_bal)), tests.cc_restricted_err(), 'ext: journal_post of a balanced one: cost_restricted');
  return next is((select status from public.journal_entries where id = v_bal), 'draft', 'it stays a draft');
  -- journal_save_draft with an existing id: no overwrite
  v_dl := (select draft_lines from public.journal_entries where id = v_bal);
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_bal, 'branch_id', v_b,
      'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 1), tests.jv_line(v_sales, 'credit', 1))))), tests.cc_restricted_err(),
    'ext: journal_save_draft over the owner''s restricted draft: cost_restricted');
  return next is((select draft_lines from public.journal_entries where id = v_bal), v_dl, 'the draft was not overwritten');
  -- an unbalanced payload against it is refused the same way (no content-dependent validation first)
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_u, 'branch_id', v_b,
      'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 1))))), tests.cc_restricted_err(), 'and so is an unbalanced payload');
  -- the other direction: a holder of the permission, and an unrestricted draft of someone else
  r := tests.cc_rpc(tests.cc_u(f, 'acc'), format('select public.journal_post(%L, %L)', c, v_bal));
  return next is(r ->> 'status', 'posted', 'accountant: posts the owner''s restricted draft');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.journal_post(%L, %L)', c, v_plain));
  return next is(r ->> 'status', 'posted', 'ext: posts the owner''s UNRESTRICTED draft as before');
  -- the creator keeps full use of his own restricted draft
  perform tests.set_claims(tests.cc_u(f, 'ext'));
  v_own := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text, 'request_id', v_req,
              'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 2222), tests.jv_line(v_cash, 'credit', 2222)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.journal_entries where id = %L', v_own)), 1::bigint, 'creator reads his restricted draft');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_own, 'branch_id', v_b,
      'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 2223), tests.jv_line(v_cash, 'credit', 2223)))));
  return next is(r ->> 'status', 'draft', 'creator re-saves it');
  -- the request-id replay path: the creator's own replay works; someone else's request id never hands content over
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('branch_id', v_b, 'request_id', v_req,
      'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 2223), tests.jv_line(v_cash, 'credit', 2223)))));
  return next is(r ->> 'id', v_own::text, 'the creator''s own replay returns his draft');
  -- the owner saves a restricted draft with a request id; ext sends the same request id (guessed or leaked)
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'request_id', 'bbbbbbbb-0000-4000-8000-000000000001', 'entry_date', tests.cc_year('jan1')::text,
            'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 3131), tests.jv_line(v_cash, 'credit', 3131))));
  perform tests.as_postgres();
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('branch_id', v_b,
      'request_id', 'bbbbbbbb-0000-4000-8000-000000000001', 'entry_date', tests.cc_year('jan1')::text,
      'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 3131), tests.jv_line(v_cash, 'credit', 3131))))), tests.cc_restricted_err(),
    'ext: another member''s restricted request id: cost_restricted (never the entry, never a conflict naming it)');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('branch_id', v_b,
      'request_id', 'bbbbbbbb-0000-4000-8000-000000000001', 'entry_date', tests.cc_year('jan1')::text,
      'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 1), tests.jv_line(v_sales, 'credit', 1))))), tests.cc_restricted_err(), 'also with different lines');
  -- the creator posts his own; once posted rule 4 applies and a replay of the post still answers him
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format('select public.journal_post(%L, %L)', c, v_own));
  return next is(r ->> 'status', 'posted', 'creator posts his own restricted draft');
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.journal_entries where id = %L', v_own)), 0::bigint, 'after posting he no longer reads it (rule 4)');
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('branch_id', v_b, 'request_id', v_req,
      'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 2223), tests.jv_line(v_cash, 'credit', 2223)))));
  return next ok(r ->> 'replayed' = 'true' and r ->> 'status' = 'posted', 'his replay of the posted entry still answers (id and status only)');
end $$;

-- ------------------------------------------------------------------ 19 R23: mapping a cost key
create or replace function tests.test_cc_19_mapping_cost_keys()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_exp uuid; v_ast uuid; v_exp2 uuid; v_cashbox uuid := (f ->> 'cash')::uuid;
  v_err jsonb; k text; v_before int;
begin
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_exp := (public.account_upsert(c, jsonb_build_object('code', '5119', 'name_ar', 'مصروف', 'type', 'expense',
              'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  v_exp2 := (public.account_upsert(c, jsonb_build_object('code', '5118', 'name_ar', 'مصروف 2', 'type', 'expense',
              'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  v_ast := (public.account_upsert(c, jsonb_build_object('code', '1148', 'name_ar', 'بضاعة بالطريق 2', 'type', 'asset',
              'parent_id', (select id from public.accounts where company_id = c and code = '114'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  -- the reviewer's reproduction: a restricted-by-nothing accountant maps inventory_loss onto the cash box
  foreach k in array array['inventory_loss', 'cogs', 'inventory_adjust'] loop
    return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, k, v_cashbox)),
      jsonb_build_object('message', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'account_id', 'code', 'cost_account_type')))),
      k || ' onto the cash box is refused');
  end loop;
  return next ok(not (select is_cost_sensitive from public.accounts where id = v_cashbox), 'the cash box was not flagged');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', f ->> 'sales')) -> 'detail' -> 'errors' -> 0 ->> 'code', 'cost_account_type', 'cogs onto a revenue account');
  return next ok(not (select is_cost_sensitive from public.accounts where id = (f ->> 'sales')::uuid), 'sales was not flagged');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', v_ast)) -> 'detail' -> 'errors' -> 0 ->> 'code', 'cost_account_type', 'cogs onto an asset account');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'goods_in_transit', v_exp)) -> 'detail' -> 'errors' -> 0 ->> 'code', 'cost_account_type', 'goods_in_transit onto an expense');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'goods_in_transit', v_cashbox)) -> 'detail' -> 'errors' -> 0 ->> 'code', 'cost_account_type', 'goods_in_transit onto a cash box');
  -- another system key
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'inventory_loss', tests.acc_id(c, 'inventory_adjust'))) -> 'detail' -> 'errors' -> 0 ->> 'code',
    'cost_account_type', 'inventory_loss onto the account that carries inventory_adjust');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', tests.acc_id(c, 'rounding'))) -> 'detail' -> 'errors' -> 0 ->> 'code',
    'cost_account_type', 'cogs onto an account that carries another key (rounding)');
  -- valid targets: flagged, audited; its own account again is fine
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', v_exp)) is null, 'cogs onto an expense leaf: ok');
  return next ok((select is_cost_sensitive from public.accounts where id = v_exp), 'and the target is flagged');
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', tests.acc_id(c, 'cogs'))) is null, 'cogs back onto its own account: ok');
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L, %L)', c, 'goods_in_transit', v_ast, f ->> 'b')) is null, 'goods_in_transit onto an asset leaf, branch level: ok');
  return next ok((select is_cost_sensitive from public.accounts where id = v_ast), 'and it is flagged');
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'inventory_adjust', v_exp2)) is null, 'inventory_adjust onto an expense leaf: ok');
  -- a caller without inventory.cost.view may not map a cost key at all; other keys are unaffected
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', v_exp)), tests.cc_restricted_err(), 'ext: mapping cogs: cost_restricted');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.account_mapping_set(%L, %L, %L)', c, 'inventory', tests.acc_id(c, 'inventory'))), tests.cc_restricted_err(), 'ext: mapping inventory: cost_restricted');
  return next ok(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.account_mapping_set(%L, %L, %L)', c, 'rounding', tests.acc_id(c, 'rounding'))) is null, 'ext: a non-cost key is as before');
  return next is(tests.cc_err(tests.cc_u(f, 'cashier'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', v_exp)) -> 'detail' ->> 'permission', 'accounting.accounts.manage', 'cashier: the usual error comes first');
  -- the three default charts pass the migration guard (no mapping of a cost key on a wrong-type account or a cash box)
  select count(*) into v_before from (
    select 1 from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
     where m.company_id = c and m.key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit')
       and (a.type is distinct from (case when m.key = 'goods_in_transit' then 'asset' else 'expense' end)
            or exists (select 1 from public.cash_accounts ca where ca.company_id = m.company_id and ca.account_id = m.account_id))) x;
  return next is(v_before, 0, 'the guard''s predicate finds nothing after valid mappings');
end $$;

create or replace function tests.test_cc_20_default_charts_pass_the_mapping_guard()
returns setof text language plpgsql as $$
declare v_act text; v_c uuid; v_n int;
begin
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    v_c := (tests.acc_new_company('cc20' || v_act || '@x.test', v_act) ->> 'company')::uuid;
    select count(*) into v_n
      from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
     where m.company_id = v_c and m.key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit')
       and (a.type is distinct from (case when m.key = 'goods_in_transit' then 'asset' else 'expense' end)
            or exists (select 1 from public.cash_accounts ca where ca.company_id = m.company_id and ca.account_id = m.account_id));
    return next is(v_n, 0, v_act || ': the default mappings of the four keys satisfy the rule');
  end loop;
end $$;

-- ------------------------------------------------------------------ 21 minors: the helper is no oracle; the re-map case across RPCs
create or replace function tests.test_cc_21_helper_membership_and_remap_rpcs()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(); c uuid := (f ->> 'c')::uuid; r jsonb; v_rev jsonb;
begin
  -- the policy helper answers only for members of the company (M1)
  return next is(tests.cc_rpc(tests.cc_u(f, 'other'), format('select to_jsonb(private.entry_cost_restricted(%L, %L, null))', c, f ->> 'restr')), 'false'::jsonb,
    'a member of another company gets false for a foreign restricted entry');
  return next is(tests.cc_rpc(tests.cc_u(f, 'other'), format($q$select to_jsonb(private.entry_cost_restricted(%L, null, jsonb_build_array(jsonb_build_object('account_id', %L))))$q$, c, f ->> 'cogs')), 'false'::jsonb,
    'nor for a foreign account id in the draft form');
  return next is(tests.cc_rpc(tests.cc_u(f, 'ext'), format('select to_jsonb(private.entry_cost_restricted(%L, %L, null))', c, f ->> 'restr')), 'true'::jsonb, 'a member gets the answer');
  -- (d) the 5119 entry becomes restricted at a re-map: the same entry through every RPC
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  perform public.account_mapping_set(c, 'cogs', (f ->> 'a5119')::uuid);
  perform tests.as_postgres();
  r := tests.cc_rpc(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L, 'from', %L, 'to', %L))$q$,
         c, f ->> 'cash', tests.cc_year('jan1'), tests.cc_year('dec31')));
  return next is(r -> 'closing_balance', '200'::jsonb, 'cash ledger: the 5119 entry''s cash line (-31) is omitted after the re-map');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.report_general_ledger(%L, jsonb_build_object('account_id', %L))$q$, c, f ->> 'a5119')), tests.cc_restricted_err(), 'the 5119 ledger is refused');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.report_balance_sheet(%L, '{}')$q$, c)), tests.cc_restricted_err(), 'balance sheet refused');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_reverse(%L, %L, 'x')$q$, c, f ->> 'remap')) -> 'detail', tests.cc_restricted_err() -> 'detail',
    'journal_reverse of the 5119 entry: cost_restricted');
end $$;

-- ------------------------------------------------------------------ 22 R23 guard: an existing cost-key mapping on a cash box / wrong-type account aborts the migration
-- The statement below is a COPY that scripts/__tests__/coa-template-drift.test.mjs compares with the migration block (between the
-- GUARD T003-CC markers); it does not run the migration file itself.
create or replace function tests.test_cc_22_mapping_guard()
returns setof text language plpgsql as $t$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_sql text; v_n bigint; v_x uuid;
begin
  v_sql := $g$
  -- ==== BEGIN GUARD T003-CC ====
  do $$
  declare
    v_msg text;
  begin
    select string_agg(format('company %s, account %s, %s on %s', a.company_id, a.code, m.key,
                             case when exists (select 1 from public.cash_accounts c where c.company_id = a.company_id and c.account_id = a.id)
                                  then 'a cash box'
                                  when a.type <> case when m.key = 'goods_in_transit' then 'asset' else 'expense' end
                                  then 'an account of type ' || a.type
                                  else 'an account that serves another role' end), '; ' order by a.company_id, a.code, m.key)
      into v_msg
      from public.account_mappings m
      join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
     where m.key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit')
       and (a.type <> case when m.key = 'goods_in_transit' then 'asset' else 'expense' end
            or exists (select 1 from public.cash_accounts c where c.company_id = a.company_id and c.account_id = a.id)
            or (a.system_key is not null and a.system_key <> m.key)
            or exists (select 1 from public.account_mappings m2
                        where m2.company_id = m.company_id and m2.account_id = m.account_id and m2.key <> m.key)
            or exists (select 1 from public.taxes t
                        where t.company_id = m.company_id and m.account_id in (t.account_in, t.account_out)));
    if v_msg is not null then
      raise exception 'cost account conflict: %', v_msg;
    end if;
  end $$;
  -- ==== END GUARD T003-CC ====
  $g$;
  perform tests.as_postgres();
  select count(*) into v_n from audit.log where company_id = c;
  execute v_sql;
  return next is((select count(*) from audit.log where company_id = c), v_n, 'clean data: the guard passes and writes nothing');
  -- a cost key on the cash box (the reviewer's reproduction, as old data)
  update public.account_mappings set account_id = (f ->> 'cash')::uuid where company_id = c and key = 'inventory_loss' and branch_id is null;
  return next throws_ok(v_sql, 'P0001', format('cost account conflict: company %s, account 1111, inventory_loss on a cash box', c), 'inventory_loss on the cash box aborts and names it');
  update public.account_mappings set account_id = tests.acc_id(c, 'inventory_loss') where company_id = c and key = 'inventory_loss' and branch_id is null;
  update public.account_mappings set account_id = (f ->> 'sales')::uuid where company_id = c and key = 'cogs' and branch_id is null;
  return next throws_ok(v_sql, 'P0001', format('cost account conflict: company %s, account 4111, cogs on an account of type revenue', c), 'cogs on a revenue account aborts');
  update public.account_mappings set account_id = tests.acc_id(c, 'cogs') where company_id = c and key = 'cogs' and branch_id is null;
  update public.account_mappings set account_id = tests.acc_id(c, 'cogs') where company_id = c and key = 'goods_in_transit' and branch_id is null;
  return next throws_ok(v_sql, 'P0001', format('cost account conflict: company %s, account 5111, cogs on an account that serves another role; company %s, account 5111, goods_in_transit on an account of type expense', c, c), 'goods_in_transit on an expense aborts');
  update public.account_mappings set account_id = tests.acc_id(c, 'goods_in_transit') where company_id = c and key = 'goods_in_transit' and branch_id is null;
  -- the RPC's other two conditions (round 2): an account that carries another system key, and one that serves another key's mapping
  update public.account_mappings set account_id = tests.acc_id(c, 'salaries_expense') where company_id = c and key = 'cogs' and branch_id is null;
  return next throws_ok(v_sql, 'P0001', format('cost account conflict: company %s, account 5211, cogs on an account that serves another role', c), 'cogs on the salaries account (another system key) aborts');
  update public.account_mappings set account_id = tests.acc_id(c, 'cogs') where company_id = c and key = 'cogs' and branch_id is null;
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_x := (public.account_upsert(c, jsonb_build_object('code', '5119', 'name_ar', 'مصروف', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  perform tests.as_postgres();
  insert into public.account_mappings (company_id, branch_id, key, account_id) values (c, (f ->> 'b')::uuid, 'sales_discount', v_x);
  insert into public.account_mappings (company_id, branch_id, key, account_id) values (c, (f ->> 'b')::uuid, 'inventory_adjust', v_x);
  return next throws_ok(v_sql, 'P0001', format('cost account conflict: company %s, account 5119, inventory_adjust on an account that serves another role', c), 'a cost key on an account that another key is mapped to aborts');
  delete from public.account_mappings where company_id = c and account_id = v_x;
  -- round 3 (minor 2): a tax account as a cost key's target
  insert into public.taxes (company_id, name_ar, rate, account_in, created_by, updated_by)
    values (c, 'ضريبة', 15, tests.acc_id(c, 'goods_in_transit'), tests.cc_u(f, 'owner'), tests.cc_u(f, 'owner'));
  return next throws_ok(v_sql, 'P0001', format('cost account conflict: company %s, account 1142, goods_in_transit on an account that serves another role', c), 'goods_in_transit on a tax account aborts');
  delete from public.taxes where company_id = c;
  execute v_sql;
  return next pass('restored: the guard passes again');
end $t$;


-- ================================================================== fix round 2 (re-review 1)

-- ------------------------------------------------------------------ 23 minor 1: the creator reads only a draft he saved last
create or replace function tests.test_cc_23_creator_reads_only_what_he_saved()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_b uuid := (f ->> 'b')::uuid; v_d uuid; r jsonb;
  v_cash uuid := (f ->> 'cash')::uuid; v_cogs uuid := (f ->> 'cogs')::uuid; v_sales uuid := (f ->> 'sales')::uuid;
begin
  perform tests.set_claims(tests.cc_u(f, 'ext'));
  v_d := (public.journal_save_draft(c, jsonb_build_object('branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
            'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 10), tests.jv_line(v_cash, 'credit', 10)))) ->> 'id')::uuid;
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.journal_entries where id = %L', v_d)), 1::bigint, 'creator reads the draft he saved');
  -- a holder of the permission re-saves it with other amounts
  perform tests.set_claims(tests.cc_u(f, 'acc'));
  perform public.journal_save_draft(c, jsonb_build_object('id', v_d, 'branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
            'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 61234.5), tests.jv_line(v_cash, 'credit', 61234.5))));
  perform tests.as_postgres();
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format('select count(*) from public.journal_entries where id = %L', v_d)), 0::bigint,
    'after another member re-saved it the creator no longer reads it (he would read the amount that member typed)');
  return next is(tests.cc_count(tests.cc_u(f, 'ext'), format($q$select count(*) from public.journal_entries where company_id = %L and draft_lines::text like '%%61234.5%%'$q$, c)), 0::bigint,
    'and no draft text carries that amount for him');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.journal_post(%L, %L)', c, v_d)), tests.cc_restricted_err(), 'journal_post: cost_restricted (no totals)');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('id', v_d, 'branch_id', v_b,
      'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cash, 'debit', 1), tests.jv_line(v_sales, 'credit', 1))))), tests.cc_restricted_err(),
    'journal_save_draft over it: cost_restricted');
  r := tests.cc_rpc(tests.cc_u(f, 'acc'), format('select public.journal_post(%L, %L)', c, v_d));
  return next is(r ->> 'status', 'posted', 'the holder of the permission posts it');
  -- round 3 (minor 6 c): the creator's request-id replay after another member posted his draft says nothing (re-review 1 minor 2: closed
  -- by this guard, because posting sets updated_by to the poster). The first save above used a fresh request id inside the RPC, so
  -- the replay is made with an explicit one on a second draft
  declare v_rid uuid := gen_random_uuid(); v_d2 uuid; begin
    perform tests.set_claims(tests.cc_u(f, 'ext'));
    v_d2 := (public.journal_save_draft(c, jsonb_build_object('request_id', v_rid, 'branch_id', v_b, 'entry_date', tests.cc_year('jan1')::text,
              'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 10), tests.jv_line(v_cash, 'credit', 10)))) ->> 'id')::uuid;
    perform tests.set_claims(tests.cc_u(f, 'acc'));
    perform public.journal_post(c, v_d2);
    perform tests.as_postgres();
    return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_rid, 'branch_id', v_b,
        'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 10), tests.jv_line(v_cash, 'credit', 10))))), tests.cc_restricted_err(),
      'the creator''s replay (same request id, same content) after a permitted member posted his draft: cost_restricted');
    return next is(tests.cc_err(tests.cc_u(f, 'ext'), format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('request_id', v_rid, 'branch_id', v_b,
        'entry_date', tests.cc_year('jan1')::text, 'lines', jsonb_build_array(tests.jv_line(v_cogs, 'debit', 99), tests.jv_line(v_cash, 'credit', 99))))), tests.cc_restricted_err(),
      'and with other content: the same answer (no equality oracle)');
  end;
end $$;

-- ------------------------------------------------------------------ 24 minor 3: a cost key's target serves no other key
create or replace function tests.test_cc_24_mapping_other_key_target()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_x uuid; v_y uuid; v_z uuid; v_e jsonb;
begin
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_x := (public.account_upsert(c, jsonb_build_object('code', '5219', 'name_ar', 'رواتب مخصص', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '521'))) ->> 'id')::uuid;
  v_y := (public.account_upsert(c, jsonb_build_object('code', '1159', 'name_ar', 'سلف مخصص', 'type', 'asset',
            'parent_id', (select id from public.accounts where company_id = c and code = '115'))) ->> 'id')::uuid;
  v_z := (public.account_upsert(c, jsonb_build_object('code', '5218', 'name_ar', 'مصروف فرع', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '521'))) ->> 'id')::uuid;
  perform public.account_mapping_set(c, 'salaries_expense', v_x);
  perform public.account_mapping_set(c, 'employee_advances', v_y);
  perform public.account_mapping_set(c, 'sales_discount', v_z, (f ->> 'b')::uuid);   -- a branch-level mapping of another key
  perform tests.as_postgres();
  -- the reviewer's two reproductions, and the branch-level one
  v_e := jsonb_build_object('message', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'account_id', 'code', 'cost_account_type'))));
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', v_x)), v_e, 'cogs onto the account salaries_expense is mapped to');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'goods_in_transit', v_y)), v_e, 'goods_in_transit onto the employee_advances target');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'inventory_loss', v_z)), v_e, 'inventory_loss onto a branch-level target of another key');
  return next ok(not (select bool_or(is_cost_sensitive) from public.accounts where id in (v_x, v_y, v_z)), 'none of them was flagged');
  -- the same key again, at company and branch level, is fine
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L, %L)', c, 'cogs', tests.acc_id(c, 'cogs'), f ->> 'b')) is null,
    'cogs onto its own account at branch level: ok');
end $$;


-- ================================================================== fix round 3 (re-review 2)

-- ------------------------------------------------------------------ 25 minors 1 and 2: the reverse direction, and tax accounts
create or replace function tests.test_cc_25_noncost_keys_and_tax_accounts()
returns setof text language plpgsql as $$
declare
  f jsonb := tests.cc_new(false); c uuid := (f ->> 'c')::uuid; v_x uuid; v_t uuid; v_g uuid; v_e jsonb; v_act text; v_c uuid; v_n int;
begin
  v_e := jsonb_build_object('message', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'account_id', 'code', 'cost_account_type'))));
  -- minor 1: the reviewer's reproduction (salaries_expense onto 5113), by the owner and by a restricted accountant
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'salaries_expense', tests.acc_id(c, 'inventory_loss'))), v_e,
    'salaries_expense onto 5113 (inventory_loss): cost_account_type (owner)');
  return next is(tests.cc_err(tests.cc_u(f, 'ext'), format('select public.account_mapping_set(%L, %L, %L)', c, 'salaries_expense', tests.acc_id(c, 'inventory_loss'))), v_e,
    'salaries_expense onto 5113: cost_account_type (restricted accountant)');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'fx_loss', tests.acc_id(c, 'inventory_adjust'))), v_e,
    'fx_loss onto 5114 (inventory_adjust): cost_account_type');
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L, %L)', c, 'sales_discount', tests.acc_id(c, 'cogs'), f ->> 'b')), v_e,
    'sales_discount onto 5111 at branch level: cost_account_type');
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_x := (public.account_upsert(c, jsonb_build_object('code', '5119', 'name_ar', 'تكلفة مخصص', 'type', 'expense',
            'parent_id', (select id from public.accounts where company_id = c and code = '511'))) ->> 'id')::uuid;
  perform public.account_mapping_set(c, 'cogs', v_x);   -- a custom account that becomes the cogs target (flagged)
  perform tests.as_postgres();
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'salaries_expense', v_x)), v_e,
    'salaries_expense onto a custom account that is the cogs target (flagged): cost_account_type');
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'cogs', tests.acc_id(c, 'cogs'))) is null,
    'the cost keys themselves are not restricted by the new rule: cogs back onto 5111');
  return next ok(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'salaries_expense', tests.acc_id(c, 'salaries_expense'))) is null,
    'a non-cost key onto an ordinary account: ok');
  return next is((select count(*)::int from public.account_mappings where company_id = c and key = 'salaries_expense' and account_id in (select id from public.accounts where company_id = c and is_cost_sensitive)), 0,
    'no non-cost key is mapped onto a cost-sensitive account');
  -- the three default templates keep that property
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    v_c := (tests.acc_new_company('cc25' || v_act || '@x.test', v_act) ->> 'company')::uuid;
    select count(*) into v_n from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
     where m.company_id = v_c and a.is_cost_sensitive and m.key not in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims');
    return next is(v_n, 0, v_act || ': no non-cost default mapping points at a cost-sensitive account');
    -- and every default mapping can be set again through the RPC (the new rule refuses none of them)
    perform tests.set_claims((select user_id from public.company_members where company_id = v_c and role = 'owner'));
    select count(*) into v_n from public.account_mappings m where m.company_id = v_c and m.branch_id is null
       and (select count(*) from (select public.account_mapping_set(v_c, m.key, m.account_id)) z) = 1;
    perform tests.as_postgres();
    return next ok(v_n > 0, v_act || ': every default mapping re-sets through account_mapping_set (' || v_n || ')');
  end loop;
  -- minor 2: a tax account as a cost key's target
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_t := (public.account_upsert(c, jsonb_build_object('code', '1158', 'name_ar', 'ضريبة مدخلات مخصصة', 'type', 'asset',
            'parent_id', (select id from public.accounts where company_id = c and code = '115'))) ->> 'id')::uuid;
  perform public.tax_upsert(c, jsonb_build_object('name_ar', 'ضريبة', 'rate', 15, 'is_inclusive', false, 'account_in', v_t));
  perform tests.as_postgres();
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format('select public.account_mapping_set(%L, %L, %L)', c, 'goods_in_transit', v_t)), v_e,
    'goods_in_transit onto a tax input account: cost_account_type');
  return next ok(not (select is_cost_sensitive from public.accounts where id = v_t), 'the tax account was not flagged');
  -- tax_upsert refuses a cost-sensitive account (a custom asset account that is the goods_in_transit target)
  perform tests.set_claims(tests.cc_u(f, 'owner'));
  v_g := (public.account_upsert(c, jsonb_build_object('code', '1157', 'name_ar', 'بضاعة بالطريق مخصص', 'type', 'asset',
            'parent_id', (select id from public.accounts where company_id = c and code = '115'))) ->> 'id')::uuid;
  perform public.account_mapping_set(c, 'goods_in_transit', v_g);
  perform tests.as_postgres();
  return next is(tests.cc_err(tests.cc_u(f, 'owner'), format($q$select public.tax_upsert(%L, %L::jsonb)$q$, c,
      jsonb_build_object('name_ar', 'ضريبة ٢', 'rate', 5, 'is_inclusive', false, 'account_in', v_g))),
    jsonb_build_object('message', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'account_in', 'code', 'not_allowed')))),
    'tax_upsert: a cost-sensitive account is not a tax account (not_allowed)');
end $$;
