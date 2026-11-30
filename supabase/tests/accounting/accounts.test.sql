-- T002 Task 1: chart of accounts, templates and account mappings.
-- Tests run as postgres; identity via tests.set_claims (private.* has no USAGE for authenticated).

-- Creates a user and a company through the real onboarding RPC (so the template and mappings are copied).
-- Leaves the claims set to the new owner. Returns {user, company, branch}.
create or replace function tests.acc_new_company(p_email text, p_activity text default 'supermarket')
returns jsonb language plpgsql as $$
declare
  v_u uuid := tests.create_user(p_email);
  r jsonb;
begin
  perform tests.set_claims(v_u);
  r := public.onboarding_create_company(jsonb_build_object(
         'request_id', gen_random_uuid(), 'name', 'شركة ' || p_email, 'branch_name', 'الرئيسي',
         'activity_type', p_activity));
  return jsonb_build_object('user', v_u, 'company', r -> 'company_id', 'branch', r -> 'branch_id');
end $$;

create or replace function tests.acc_id(p_company uuid, p_key text)
returns uuid language sql as
$$ select id from public.accounts where company_id = p_company and system_key = p_key $$;

-- ------------------------------------------------------------------ 22 system keys, once each
create or replace function tests.test_accounts_01_system_keys_once()
returns setof text language plpgsql as $$
declare
  v_keys constant text[] := array['cash','bank_default','ar','ap','inventory','cogs','sales','sales_returns',
    'sales_discount','tax_output','tax_input','fx_diff','rounding','cash_over_short','inventory_loss',
    'inventory_adjust','goods_in_transit','salaries_expense','salaries_payable','employee_advances',
    'opening_balance','retained_earnings'];
  v_k text; v_c uuid; v_act text;
begin
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    v_c := (tests.acc_new_company('acc1' || v_act || '@x.test', v_act) ->> 'company')::uuid;
    return next is(cardinality(v_keys), 22, 'the list under test has 22 keys');
    foreach v_k in array v_keys loop
      return next is((select count(*)::int from public.accounts where company_id = v_c and system_key = v_k), 1,
        v_act || ': system key ' || v_k || ' exactly once');
    end loop;
    return next is((select count(*)::int from public.accounts where company_id = v_c and system_key is not null), 22,
      v_act || ': no other system keys');
    return next is((select count(*)::int from public.accounts
                     where company_id = v_c and system_key is not null and (is_group or not is_active)), 0,
      v_act || ': system accounts are active postable accounts');
  end loop;
end $$;

-- ------------------------------------------------------------------ templates
create or replace function tests.test_accounts_02_templates_supermarket_wholesale_other()
returns setof text language plpgsql as $$
declare
  v_s uuid := (tests.acc_new_company('acc2s@x.test', 'supermarket') ->> 'company')::uuid;
  v_w uuid := (tests.acc_new_company('acc2w@x.test', 'wholesale') ->> 'company')::uuid;
  v_o uuid := (tests.acc_new_company('acc2o@x.test', 'other') ->> 'company')::uuid;
begin
  return next is((select count(*)::int from private.coa_templates where activity_type = 'supermarket' and system_key is not null), 22,
    'supermarket template has the 22 system keys');
  return next is((select count(*)::int from private.coa_templates where activity_type = 'wholesale' and system_key is not null), 22,
    'wholesale template has the same 22 system keys');
  return next is((select count(*)::int from private.coa_templates where activity_type not in ('supermarket', 'wholesale')), 0,
    'only the two templates exist');
  return next is((select count(*)::int from public.accounts where company_id = v_w and name_ar = 'عملاء الجملة'), 1,
    'wholesale has the wholesale-customers account');
  return next is((select count(*)::int from public.accounts where company_id = v_w and name_ar = 'خصم كمية'), 1,
    'wholesale has the quantity-discount account');
  return next is((select count(*)::int from public.accounts where company_id = v_s and name_ar in ('عملاء الجملة', 'خصم كمية')), 0,
    'supermarket has neither');
  return next is((select count(*)::int from public.accounts where company_id = v_o),
                 (select count(*)::int from public.accounts where company_id = v_s),
                 'activity other uses the supermarket template');
  return next is((select count(*)::int from public.accounts where company_id = v_w),
                 (select count(*)::int from public.accounts where company_id = v_s) + 2,
                 'wholesale = supermarket + 2 accounts');
  return next is((select count(*)::int from public.accounts a
                   where a.company_id = v_s and a.parent_id is not null
                     and not exists (select 1 from public.accounts p
                                      where p.company_id = a.company_id and p.id = a.parent_id and p.is_group)), 0,
    'every parent in the copied tree is a group account of the same company');
  return next is((select count(*)::int from public.accounts a
                   where a.company_id = v_s and a.parent_id is not null
                     and not exists (select 1 from public.accounts p where p.id = a.parent_id and p.type = a.type)), 0,
    'children have the type of their parent');
end $$;

-- ------------------------------------------------------------------ default mappings
create or replace function tests.test_accounts_03_default_mappings()
returns setof text language plpgsql as $$
declare
  v_c uuid := (tests.acc_new_company('acc3@x.test') ->> 'company')::uuid;
begin
  return next is((select count(*)::int from public.account_mappings where company_id = v_c), 22, '22 default mappings');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c and branch_id is not null), 0,
    'all company-level');
  return next is((select count(*)::int from public.account_mappings m join public.accounts a on a.id = m.account_id
                   where m.company_id = v_c and a.system_key = m.key), 22,
    'each key maps to the account with that system_key');
end $$;

-- ------------------------------------------------------------------ account_deactivate
create or replace function tests.test_accounts_04_deactivate()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc4@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_user uuid := (r ->> 'user')::uuid; v_plain uuid; v_line uuid; v_mapped uuid; v_child uuid; v_parent uuid;
  v_detail text;
begin
  -- system account
  begin
    perform public.account_deactivate(v_c, tests.acc_id(v_c, 'cash'));
    return next fail('system account must not deactivate');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'IN_USE', 'system account => IN_USE');
    return next is(v_detail::jsonb ->> 'reason', 'system', 'reason system');
  end;
  return next ok((select is_active from public.accounts where id = tests.acc_id(v_c, 'cash')), 'system account still active');

  -- account with journal lines (journal_lines arrives in Task 4: stand-in with the one column the check reads)
  v_line := (public.account_upsert(v_c, '{"code":"9001","name_ar":"عليه قيود","type":"expense"}') ->> 'id')::uuid;
  create table if not exists public.journal_lines (account_id uuid not null);
  insert into public.journal_lines (account_id) values (v_line);
  return next throws_ok(format($q$select public.account_deactivate(%L, %L)$q$, v_c, v_line),
    'P0001', 'IN_USE', 'account with journal lines => IN_USE');
  return next ok((select is_active from public.accounts where id = v_line), 'account with lines still active');

  -- mapped account
  v_mapped := (public.account_upsert(v_c, '{"code":"9002","name_ar":"مربوط","type":"revenue"}') ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'sales', v_mapped);
  return next throws_ok(format($q$select public.account_deactivate(%L, %L)$q$, v_c, v_mapped),
    'P0001', 'IN_USE', 'mapped account => IN_USE');

  -- group with an active child
  v_parent := (public.account_upsert(v_c, '{"code":"9003","name_ar":"أب","type":"expense","is_group":true}') ->> 'id')::uuid;
  v_child := (public.account_upsert(v_c, jsonb_build_object('code', '9004', 'name_ar', 'ابن', 'type', 'expense', 'parent_id', v_parent)) ->> 'id')::uuid;
  return next throws_ok(format($q$select public.account_deactivate(%L, %L)$q$, v_c, v_parent),
    'P0001', 'IN_USE', 'group with active child => IN_USE');

  -- plain account
  v_plain := (public.account_upsert(v_c, '{"code":"9005","name_ar":"عادي","type":"expense"}') ->> 'id')::uuid;
  return next is(public.account_deactivate(v_c, v_plain), jsonb_build_object('id', v_plain, 'is_active', false), 'plain account deactivates');
  return next ok(not (select is_active from public.accounts where id = v_plain), 'plain account inactive');
  return next is(public.account_deactivate(v_c, v_plain), jsonb_build_object('id', v_plain, 'is_active', false), 'deactivate is idempotent');
  -- child first, then the parent can go
  perform public.account_deactivate(v_c, v_child);
  return next lives_ok(format($q$select public.account_deactivate(%L, %L)$q$, v_c, v_parent), 'group deactivates once children are inactive');

  return next throws_ok(format($q$select public.account_deactivate(%L, gen_random_uuid())$q$, v_c), 'P0001', 'NOT_FOUND', 'unknown account => NOT_FOUND');
end $$;

-- ------------------------------------------------------------------ account_upsert
create or replace function tests.test_accounts_05_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc5@x.test'); v_c uuid := (r ->> 'company')::uuid;
  v_leaf uuid; v_grp uuid; v_sub uuid; v_row public.accounts; v_detail text; v_cash uuid := tests.acc_id(v_c, 'cash');
begin
  v_leaf := (public.account_upsert(v_c, '{"code":"9100","name_ar":"حساب","type":"asset"}') ->> 'id')::uuid;
  select * into v_row from public.accounts where id = v_leaf;
  return next is(v_row.currency, 'SDG', 'currency defaults to SDG');
  return next is(v_row.is_group, false, 'is_group defaults to false');
  return next ok(v_row.is_active and v_row.system_key is null and v_row.parent_id is null, 'active, no system key, no parent');

  -- child under a non-group account
  begin
    perform public.account_upsert(v_c, jsonb_build_object('code', '9101', 'name_ar', 'فرعي', 'type', 'asset', 'parent_id', v_leaf));
    return next fail('expected VALIDATION_FAILED');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'child under a non-group account => VALIDATION_FAILED');
    return next ok((v_detail::jsonb -> 'errors') @> '[{"field":"parent_id","code":"not_group"}]'::jsonb, 'detail names parent_id/not_group');
  end;
  return next is((select count(*)::int from public.accounts where company_id = v_c and code = '9101'), 0, 'nothing was created');

  -- child under a group works; moving under a non-group fails
  v_grp := (public.account_upsert(v_c, '{"code":"9200","name_ar":"مجموعة","type":"asset","is_group":true}') ->> 'id')::uuid;
  v_sub := (public.account_upsert(v_c, jsonb_build_object('code', '9201', 'name_ar', 'تحتها', 'type', 'asset', 'parent_id', v_grp)) ->> 'id')::uuid;
  return next is((select parent_id from public.accounts where id = v_sub), v_grp, 'child created under a group');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', %L))$q$, v_c, v_sub, v_leaf),
    'P0001', 'VALIDATION_FAILED', 'moving under a non-group => VALIDATION_FAILED');
  -- cycle: group under its own child group is rejected; under itself too
  perform public.account_upsert(v_c, jsonb_build_object('id', v_sub, 'is_group', true));
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', %L))$q$, v_c, v_grp, v_sub),
    'P0001', 'VALIDATION_FAILED', 'parent cycle => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'parent_id', %L))$q$, v_c, v_grp, v_grp),
    'P0001', 'VALIDATION_FAILED', 'own parent => VALIDATION_FAILED');
  -- a group with children cannot stop being a group
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'is_group', false))$q$, v_c, v_grp),
    'P0001', 'VALIDATION_FAILED', 'group with children cannot become a leaf');

  -- duplicate code
  begin
    perform public.account_upsert(v_c, '{"code":"9100","name_ar":"مكرر","type":"asset"}');
    return next fail('expected DUPLICATE');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'DUPLICATE', 'duplicate code => DUPLICATE');
    return next is(v_detail::jsonb ->> 'field', 'code', 'detail.field = code');
  end;

  -- other validation
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9300","name_ar":"x","type":"income"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'bad type');
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9300","name_ar":"x","type":"asset","currency":"EUR"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'bad currency');
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9 3","name_ar":"x","type":"asset"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'bad code');
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9300","name_ar":"  ","type":"asset"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'blank name');
  return next throws_ok(format($q$select public.account_upsert(%L, '{"name_ar":"x","type":"asset"}')$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'code required on create');
  return next throws_ok(format($q$select public.account_upsert(%L, '[]')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'payload must be an object');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'x'))$q$, v_c),
    'P0001', 'NOT_FOUND', 'unknown id => NOT_FOUND');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('code', '9301', 'name_ar', 'x', 'type', 'asset', 'parent_id', gen_random_uuid()))$q$, v_c),
    'P0001', 'VALIDATION_FAILED', 'unknown parent => VALIDATION_FAILED');

  -- update: rename a leaf, USD currency
  perform public.account_upsert(v_c, jsonb_build_object('id', v_leaf, 'name_ar', 'اسم جديد', 'name_en', 'New', 'currency', 'USD'));
  return next is((select name_ar || '/' || name_en || '/' || currency from public.accounts where id = v_leaf), 'اسم جديد/New/USD', 'update applies');

  -- system accounts: rename and recode allowed, structural fields immutable, key untouched
  perform public.account_upsert(v_c, jsonb_build_object('id', v_cash, 'name_ar', 'الخزنة', 'system_key', 'ar'));
  return next is((select name_ar || '/' || system_key from public.accounts where id = v_cash), 'الخزنة/cash', 'system account renamed, system_key unchanged');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'type', 'expense'))$q$, v_c, v_cash),
    'P0001', 'VALIDATION_FAILED', 'system account type is immutable');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'is_group', true))$q$, v_c, v_cash),
    'P0001', 'VALIDATION_FAILED', 'system account is_group is immutable');
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'currency', 'USD'))$q$, v_c, v_cash),
    'P0001', 'VALIDATION_FAILED', 'system account currency is immutable');
end $$;

-- leaf -> group is refused for a mapped account and for one with entries
create or replace function tests.test_accounts_05b_leaf_to_group_in_use()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc5b@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b uuid := (r ->> 'branch')::uuid;
  v_map uuid; v_line uuid; v_free uuid; v_detail text;
begin
  v_map := (public.account_upsert(v_c, '{"code":"9800","name_ar":"مربوط","type":"asset"}') ->> 'id')::uuid;
  perform public.account_mapping_set(v_c, 'cash', v_map, v_b);
  begin
    perform public.account_upsert(v_c, jsonb_build_object('id', v_map, 'is_group', true));
    return next fail('expected VALIDATION_FAILED');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'mapped leaf cannot become a group');
    return next ok((v_detail::jsonb -> 'errors') @> '[{"field":"is_group","code":"in_use"}]'::jsonb, 'detail is_group/in_use');
  end;
  return next ok(not (select is_group from public.accounts where id = v_map), 'mapped account is still a leaf');

  v_line := (public.account_upsert(v_c, '{"code":"9801","name_ar":"عليه قيود","type":"asset"}') ->> 'id')::uuid;
  create table if not exists public.journal_lines (account_id uuid not null);
  insert into public.journal_lines (account_id) values (v_line);
  return next throws_ok(format($q$select public.account_upsert(%L, jsonb_build_object('id', %L, 'is_group', true))$q$, v_c, v_line),
    'P0001', 'VALIDATION_FAILED', 'leaf with journal lines cannot become a group');

  v_free := (public.account_upsert(v_c, '{"code":"9802","name_ar":"حر","type":"asset"}') ->> 'id')::uuid;
  perform public.account_upsert(v_c, jsonb_build_object('id', v_free, 'is_group', true));
  return next ok((select is_group from public.accounts where id = v_free), 'an unused leaf can become a group');
end $$;

-- ------------------------------------------------------------------ account_mapping_set + mapped_account
create or replace function tests.test_accounts_06_mapped_account_branch_first()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc6@x.test'); v_c uuid := (r ->> 'company')::uuid; v_b1 uuid := (r ->> 'branch')::uuid;
  v_b2 uuid := gen_random_uuid(); v_b3 uuid := gen_random_uuid();
  v_co uuid := tests.acc_id(v_c, 'cash'); v_br uuid; v_detail text;
begin
  insert into public.branches (id, company_id, code, name_ar) values (v_b2, v_c, 'B2', 'فرع ٢'), (v_b3, v_c, 'B3', 'فرع ٣');
  v_br := (public.account_upsert(v_c, '{"code":"9400","name_ar":"صندوق الفرع الثاني","type":"asset"}') ->> 'id')::uuid;

  return next is(private.mapped_account(v_c, v_b1, 'cash'), v_co, 'no branch mapping => company mapping');
  return next is(private.mapped_account(v_c, null, 'cash'), v_co, 'null branch => company mapping');

  perform public.account_mapping_set(v_c, 'cash', v_br, v_b2);
  return next is(private.mapped_account(v_c, v_b2, 'cash'), v_br, 'branch with its own mapping gets it');
  return next is(private.mapped_account(v_c, v_b1, 'cash'), v_co, 'other branch still gets the company mapping');
  return next is(private.mapped_account(v_c, v_b3, 'cash'), v_co, 'third branch gets the company mapping');
  return next is(private.mapped_account(v_c, null, 'cash'), v_co, 'null branch still the company mapping');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c and key = 'cash'), 2, 'one company row + one branch row');

  -- replacing, not duplicating
  perform public.account_mapping_set(v_c, 'cash', v_co, v_b2);
  return next is(private.mapped_account(v_c, v_b2, 'cash'), v_co, 'branch mapping replaced');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c and key = 'cash' and branch_id = v_b2), 1, 'still one branch row');
  perform public.account_mapping_set(v_c, 'cash', v_br);
  return next is(private.mapped_account(v_c, v_b1, 'cash'), v_br, 'company mapping replaced');
  return next is((select count(*)::int from public.account_mappings where company_id = v_c and key = 'cash' and branch_id is null), 1, 'still one company row');

  -- missing mapping
  delete from public.account_mappings where company_id = v_c and key = 'sales';
  begin
    perform private.mapped_account(v_c, v_b1, 'sales');
    return next fail('expected VALIDATION_FAILED');
  exception when others then
    get stacked diagnostics v_detail = pg_exception_detail;
    return next is(sqlerrm, 'VALIDATION_FAILED', 'missing mapping => VALIDATION_FAILED');
    return next ok((v_detail::jsonb -> 'errors') @> '[{"field":"account_mapping","key":"sales"}]'::jsonb,
      'detail has field account_mapping and the key');
  end;
  return next throws_ok(format($q$select private.mapped_account(%L, null, 'nope')$q$, v_c), 'P0001', 'VALIDATION_FAILED', 'unknown key => VALIDATION_FAILED');
  return next throws_ok(format($q$select private.mapped_account(gen_random_uuid(), null, 'cash')$q$), 'P0001', 'VALIDATION_FAILED', 'other company has no mapping');
end $$;

create or replace function tests.test_accounts_07_mapping_set_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc7@x.test'); v_c uuid := (r ->> 'company')::uuid;
  r2 jsonb := tests.acc_new_company('acc7b@x.test'); v_c2 uuid := (r2 ->> 'company')::uuid; v_b2 uuid := (r2 ->> 'branch')::uuid;
  v_grp uuid; v_off uuid; v_foreign uuid := tests.acc_id((r2 ->> 'company')::uuid, 'sales'); v_ok uuid;
begin
  perform tests.set_claims((r ->> 'user')::uuid);
  v_grp := (select id from public.accounts where company_id = v_c and is_group limit 1);
  v_off := (public.account_upsert(v_c, '{"code":"9500","name_ar":"معطل","type":"revenue"}') ->> 'id')::uuid;
  perform public.account_deactivate(v_c, v_off);
  v_ok := (public.account_upsert(v_c, '{"code":"9501","name_ar":"سليم","type":"revenue"}') ->> 'id')::uuid;

  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', %L)$q$, v_c, v_grp), 'P0001', 'VALIDATION_FAILED', 'group account cannot be mapped');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', %L)$q$, v_c, v_off), 'P0001', 'VALIDATION_FAILED', 'inactive account cannot be mapped');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', %L)$q$, v_c, v_foreign), 'P0001', 'NOT_FOUND', 'account of another company => NOT_FOUND');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', gen_random_uuid())$q$, v_c), 'P0001', 'NOT_FOUND', 'unknown account => NOT_FOUND');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'bogus', %L)$q$, v_c, v_ok), 'P0001', 'VALIDATION_FAILED', 'unknown key => VALIDATION_FAILED');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', %L, %L)$q$, v_c, v_ok, v_b2), 'P0001', 'BRANCH_OUT_OF_SCOPE', 'branch of another company => BRANCH_OUT_OF_SCOPE');
  return next is(public.account_mapping_set(v_c, 'sales', v_ok) ->> 'account_id', v_ok::text, 'valid mapping is set');
  return next is(private.mapped_account(v_c, null, 'sales'), v_ok, 'and mapped_account sees it');
  return next is(private.mapped_account(v_c2, null, 'sales'), v_foreign, 'the other company is untouched');
end $$;

-- ------------------------------------------------------------------ permissions
create or replace function tests.test_accounts_08_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc8@x.test'); v_c uuid := (r ->> 'company')::uuid; v_owner uuid := (r ->> 'user')::uuid;
  v_cash_user uuid := tests.create_user('acc8c@x.test'); v_acc uuid := tests.create_user('acc8a@x.test');
  v_ext uuid := tests.create_user('acc8e@x.test'); v_out uuid := tests.create_user('acc8o@x.test');
  v_sales uuid := tests.acc_id(v_c, 'sales'); v_new uuid;
begin
  perform tests.add_member(v_c, v_cash_user, 'cashier', null);
  perform tests.add_member(v_c, v_acc, 'accountant', null);
  perform tests.add_member(v_c, v_ext, 'external_accountant', null);

  perform tests.set_claims(v_cash_user);
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9600","name_ar":"x","type":"asset"}')$q$, v_c),
    'P0001', 'INSUFFICIENT_PERMISSION', 'cashier account_upsert => INSUFFICIENT_PERMISSION');
  return next throws_ok(format($q$select public.account_deactivate(%L, %L)$q$, v_c, v_sales), 'P0001', 'INSUFFICIENT_PERMISSION', 'cashier account_deactivate');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', %L)$q$, v_c, v_sales), 'P0001', 'INSUFFICIENT_PERMISSION', 'cashier account_mapping_set');

  perform tests.set_claims(v_out);
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9600","name_ar":"x","type":"asset"}')$q$, v_c),
    'P0001', 'NOT_A_MEMBER', 'non-member => NOT_A_MEMBER');
  perform tests.set_claims(null);
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9600","name_ar":"x","type":"asset"}')$q$, v_c),
    'P0001', 'NOT_AUTHENTICATED', 'no session => NOT_AUTHENTICATED');

  perform tests.set_claims(v_acc);
  v_new := (public.account_upsert(v_c, '{"code":"9601","name_ar":"من المحاسب","type":"asset"}') ->> 'id')::uuid;
  return next ok(v_new is not null, 'accountant can upsert');
  perform tests.set_claims(v_ext);
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'sales', %L)$q$, v_c, v_sales), 'external accountant can set a mapping');

  -- read-only company
  perform tests.as_postgres();
  update public.companies set status = 'read_only' where id = v_c;
  perform tests.set_claims(v_owner);
  return next throws_ok(format($q$select public.account_upsert(%L, '{"code":"9602","name_ar":"x","type":"asset"}')$q$, v_c), 'P0001', 'SUBSCRIPTION_READ_ONLY', 'read_only: account_upsert');
  return next throws_ok(format($q$select public.account_deactivate(%L, %L)$q$, v_c, v_new), 'P0001', 'SUBSCRIPTION_READ_ONLY', 'read_only: account_deactivate');
  return next throws_ok(format($q$select public.account_mapping_set(%L, 'sales', %L)$q$, v_c, v_sales), 'P0001', 'SUBSCRIPTION_READ_ONLY', 'read_only: account_mapping_set');
end $$;

-- ------------------------------------------------------------------ audit
create or replace function tests.test_accounts_09_audit()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.acc_new_company('acc9@x.test'); v_c uuid := (r ->> 'company')::uuid; v_before bigint; v_id uuid;
begin
  select coalesce(max(id), 0) into v_before from audit.log;
  v_id := (public.account_upsert(v_c, '{"code":"9700","name_ar":"مدقق","type":"expense"}') ->> 'id')::uuid;
  return next ok(exists (select 1 from audit.log where id > v_before and company_id = v_c and table_name = 'accounts'
                          and record_id = v_id and action = 'insert'), 'account_upsert is audited');
  select coalesce(max(id), 0) into v_before from audit.log;
  perform public.account_deactivate(v_c, v_id);
  return next ok(exists (select 1 from audit.log where id > v_before and company_id = v_c and table_name = 'accounts'
                          and record_id = v_id and action = 'update'), 'account_deactivate is audited');
  select coalesce(max(id), 0) into v_before from audit.log;
  perform public.account_mapping_set(v_c, 'sales', tests.acc_id(v_c, 'cash'));
  return next ok(exists (select 1 from audit.log where id > v_before and company_id = v_c and table_name = 'account_mappings'), 'account_mapping_set is audited');
  return next ok(exists (select 1 from audit.log where company_id = v_c and table_name = 'accounts' and action = 'insert'
                          and member_id is not null), 'onboarding copy is audited with the member');
end $$;

-- ------------------------------------------------------------------ RLS and grants
create or replace function tests.test_accounts_10_rls_and_grants()
returns setof text language plpgsql as $$
declare
  a jsonb := tests.acc_new_company('acc10a@x.test'); b jsonb := tests.acc_new_company('acc10b@x.test');
  v_ca uuid := (a ->> 'company')::uuid; v_cb uuid := (b ->> 'company')::uuid;
  v_own bigint; v_other bigint; v_own_m bigint; v_other_m bigint; v_ins text; v_upd text; v_del text; v_insm text;
  v_anon bigint := -1;
begin
  perform tests.as_user((a ->> 'user')::uuid);
  select count(*) into v_own from public.accounts where company_id = v_ca;
  select count(*) into v_other from public.accounts where company_id = v_cb;
  select count(*) into v_own_m from public.account_mappings where company_id = v_ca;
  select count(*) into v_other_m from public.account_mappings where company_id = v_cb;
  begin
    insert into public.accounts (company_id, code, name_ar, type) values (v_ca, 'X1', 'x', 'asset');
    v_ins := 'allowed';
  exception when others then v_ins := sqlstate; end;
  begin
    update public.accounts set name_ar = 'hack' where company_id = v_ca;
    v_upd := 'allowed';
  exception when others then v_upd := sqlstate; end;
  begin
    delete from public.accounts where company_id = v_ca;
    v_del := 'allowed';
  exception when others then v_del := sqlstate; end;
  begin
    insert into public.account_mappings (company_id, key, account_id) values (v_ca, 'x', gen_random_uuid());
    v_insm := 'allowed';
  exception when others then v_insm := sqlstate; end;
  perform tests.as_anon();
  begin
    select count(*) into v_anon from public.accounts;
  exception when others then v_anon := -2; end;
  perform tests.as_postgres();

  return next cmp_ok(v_own, '>', 20::bigint, 'member sees own accounts');
  return next is(v_other, 0::bigint, 'member sees no accounts of another company');
  return next is(v_own_m, 22::bigint, 'member sees own mappings');
  return next is(v_other_m, 0::bigint, 'member sees no mappings of another company');
  return next is(v_ins, '42501', 'direct insert into accounts is denied');
  return next is(v_upd, '42501', 'direct update of accounts is denied');
  return next is(v_del, '42501', 'direct delete from accounts is denied');
  return next is(v_insm, '42501', 'direct insert into account_mappings is denied');
  return next is(v_anon, -2::bigint, 'anon cannot read accounts');
  return next ok(not has_function_privilege('authenticated', 'private.mapped_account(uuid, uuid, text)', 'execute'), 'mapped_account is not executable by authenticated');
  return next ok(has_function_privilege('authenticated', 'public.account_upsert(uuid, jsonb)', 'execute')
                 and has_function_privilege('authenticated', 'public.account_deactivate(uuid, uuid)', 'execute')
                 and has_function_privilege('authenticated', 'public.account_mapping_set(uuid, text, uuid, uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.account_upsert(uuid, jsonb)', 'execute'), 'RPC grants: authenticated yes, anon no');
  return next ok(not has_table_privilege('authenticated', 'private.coa_templates', 'select'), 'templates are not readable by authenticated');
end $$;

-- ------------------------------------------------------------------ constraints
create or replace function tests.test_accounts_11_table_constraints()
returns setof text language plpgsql as $$
declare
  a jsonb := tests.acc_new_company('acc11a@x.test'); b jsonb := tests.acc_new_company('acc11b@x.test');
  v_ca uuid := (a ->> 'company')::uuid; v_cb uuid := (b ->> 'company')::uuid;
begin
  perform tests.as_postgres();
  return next throws_ok(format($q$insert into public.accounts (company_id, code, name_ar, type, system_key) values (%L, 'DUP1', 'x', 'asset', 'cash')$q$, v_ca),
    '23505', null, 'system_key is unique per company');
  return next throws_ok(format($q$insert into public.accounts (company_id, code, name_ar, type) values (%L, '1111', 'x', 'asset')$q$, v_ca),
    '23505', null, 'code is unique per company');
  return next is((select count(distinct company_id)::int from public.accounts where code = '1111' and company_id in (v_ca, v_cb)), 2,
    'the same code exists in two companies (uniqueness is per company)');
  return next throws_ok(format($q$insert into public.accounts (company_id, code, name_ar, type, parent_id) values (%L, 'X9', 'x', 'asset', %L)$q$, v_ca, tests.acc_id(v_cb, 'cash')),
    '23503', null, 'parent must belong to the same company');
  return next throws_ok(format($q$insert into public.accounts (company_id, code, name_ar, type) values (%L, 'X8', 'x', 'bogus')$q$, v_ca), '23514', null, 'type check');
  return next throws_ok(format($q$insert into public.account_mappings (company_id, key, account_id) values (%L, 'sales', %L)$q$, v_ca, tests.acc_id(v_ca, 'sales')),
    '23505', null, 'one company-level mapping per key');
  return next throws_ok(format($q$insert into public.account_mappings (company_id, branch_id, key, account_id) values (%L, %L, 'sales', %L)$q$,
      v_ca, (a ->> 'branch')::uuid, tests.acc_id(v_cb, 'sales')),
    '23503', null, 'mapping account must belong to the same company');
  return next throws_ok(format($q$insert into public.account_mappings (company_id, branch_id, key, account_id) values (%L, %L, 'sales', %L)$q$,
      v_ca, (b ->> 'branch')::uuid, tests.acc_id(v_ca, 'sales')),
    '23503', null, 'mapping branch must belong to the same company');
end $$;
