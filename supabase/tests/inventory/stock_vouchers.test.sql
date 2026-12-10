-- SV-a (owner decisions O25 to O28): manual stock issue and receipt vouchers, migration 20261219000001: stock_voucher_save_draft / _cancel / _post /
-- _list / _get, stock_voucher_reason_upsert / _list, the permissions inventory.voucher and inventory.voucher.post, the move types manual_issue /
-- manual_receipt, the seeded reasons. draft -> posted, or draft -> cancelled; the storekeeper prepares AND posts in his branches (no approval).
-- Uses tests.tr_* (transfers.test.sql), tests.stk_* (stock_engine.test.sql), tests.ad_* (adjustments.test.sql: entry, audit, has_amount), tests.inv_err /
-- inv_item (catalog.test.sql), tests.ib_lines (interbranch.test.sql), tests.ir_call (imports_reports.test.sql); every helper is created before any test
-- runs; the helpers here are plpgsql so the file loads before the functions exist.
--
-- Numbers (non round on purpose). A1 in W (tests.tr_stock_a): 7 x 12.3456 + 5.5 x 20.1234: Q 12.5, V 197.10, A 15.768; 2.5 of it cost 39.42, then 1 of
-- the remaining 10 (V 157.68, A 15.768) costs 15.77. A receipt of 2 at the average 15.768 costs round(2 x 15.768, 2) = 31.54.
-- B1 (carton = 12 pieces) received at 24 per carton: 2 per piece, 12 pieces = 24.00.

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- a fixture of tr_new plus an accountant (all branches, holds inventory.cost.view) and the seeded reasons (the deferred seed of a new company runs at
-- commit, so it is fired here; the constraints go back to deferred so that later companies of the same test are not seeded before their chart exists)
create or replace function tests.sv_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.tr_new(p_email); c uuid := (r ->> 'company')::uuid; v_au uuid; v_am uuid;
begin
  perform tests.as_postgres();
  set constraints all immediate;
  set constraints all deferred;
  v_au := tests.create_user('ac.' || p_email);
  v_am := tests.add_member(c, v_au, 'accountant', null);
  return r || jsonb_build_object('acc_u', v_au, 'acc_m', v_am,
    'ri_int',  (select id from public.stock_voucher_reasons where company_id = c and direction = 'issue' and name_ar = 'استخدام داخلي'),
    'ri_gift', (select id from public.stock_voucher_reasons where company_id = c and direction = 'issue' and name_ar = 'عينات وهدايا'),
    'ri_loss', (select id from public.stock_voucher_reasons where company_id = c and direction = 'issue' and name_ar = 'أخرى'),
    'rr_noinv', (select id from public.stock_voucher_reasons where company_id = c and direction = 'receipt' and name_ar = 'إضافة بلا فاتورة'),
    'rr_adj',  (select id from public.stock_voucher_reasons where company_id = c and direction = 'receipt' and name_ar = 'فائض وتسوية'),
    'rr_other', (select id from public.stock_voucher_reasons where company_id = c and direction = 'receipt' and name_ar = 'أخرى'));
end $$;

create or replace function tests.sv_pl(r jsonb, p_dir text, p_wh text, p_reason text, p_lines jsonb, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('direction', p_dir, 'warehouse_id', r ->> p_wh, 'reason_id', r ->> p_reason, 'lines', p_lines) || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.sv_l(p_item uuid, p_unit uuid, p_qty numeric, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql immutable as $$
  select jsonb_build_object('item_id', p_item, 'unit_id', p_unit, 'qty', p_qty) || coalesce(p_extra, '{}'::jsonb) $$;

create or replace function tests.sv_save(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_voucher_save_draft(tests.tr_k(r, 'company'), p_payload);
end $$;

create or replace function tests.sv_draft(r jsonb, p_user text, p_payload jsonb)
returns uuid language plpgsql as $$ begin return (tests.sv_save(r, p_user, p_payload) ->> 'id')::uuid; end $$;

create or replace function tests.sv_serr(r jsonb, p_user text, p_payload jsonb)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_voucher_save_draft(%L, %L::jsonb)$q$, tests.tr_k(r, 'company'), p_payload));
end $$;

create or replace function tests.sv_post(r jsonb, p_user text, p_id uuid, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.stock_voucher_post(tests.tr_k(r, 'company'), p_id, p_req);
end $$;

create or replace function tests.sv_perr(r jsonb, p_user text, p_id uuid, p_req uuid default null)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_voucher_post(%L, %L, %L::uuid)$q$, tests.tr_k(r, 'company'), p_id, p_req));
end $$;

create or replace function tests.sv_cancel(r jsonb, p_user text, p_id uuid)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(format($q$select public.stock_voucher_cancel(%L, %L, 'سبب')$q$, tests.tr_k(r, 'company'), p_id));
end $$;

-- any read / write RPC as a user, the error (or null) and the result
create or replace function tests.sv_rd(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  execute p_sql into v;
  return v;
end $$;
create or replace function tests.sv_rerr(r jsonb, p_user text, p_sql text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return tests.inv_err(p_sql);
end $$;

create or replace function tests.sv_get(r jsonb, p_user text, p_id uuid)
returns jsonb language plpgsql as $$ begin return tests.sv_rd(r, p_user, format('select public.stock_voucher_get(%L, %L)', tests.tr_k(r, 'company'), p_id)); end $$;
create or replace function tests.sv_list(r jsonb, p_user text, p_filters jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$ begin return tests.sv_rd(r, p_user, format('select public.stock_voucher_list(%L, %L::jsonb)', tests.tr_k(r, 'company'), p_filters)); end $$;

create or replace function tests.sv_entry(p_company uuid, p_doc uuid)
returns uuid language plpgsql as $$ begin return tests.ad_entry(p_company, p_doc, 'stock_voucher'); end $$;

create or replace function tests.sv_status(p_id uuid)
returns text language plpgsql as $$
declare v text;
begin
  perform tests.as_postgres();
  select status into v from public.stock_vouchers where id = p_id;
  return v;
end $$;

-- the money of a posted voucher: the engine's cost_amounts of its moves against the lines of its entry and the stored line costs
create or replace function tests.sv_money(p_company uuid, p_doc uuid)
returns jsonb language plpgsql as $$
declare v_e uuid := tests.sv_entry(p_company, p_doc);
begin
  perform tests.as_postgres();
  return jsonb_build_object(
    'moves', (select count(*) from public.stock_moves m where m.company_id = p_company and m.source_type = 'stock_voucher' and m.source_id = p_doc),
    'engine', (select coalesce(abs(sum(k.cost_amount)), 0) from public.stock_move_costs k join public.stock_moves m on m.id = k.move_id
                where m.company_id = p_company and m.source_type = 'stock_voucher' and m.source_id = p_doc),
    'stored', (select coalesce(sum(k.cost_amount), 0) from public.stock_voucher_line_costs k where k.company_id = p_company and k.voucher_id = p_doc),
    'inv', (select coalesce(sum(l.debit + l.credit), 0) from public.journal_lines l join public.accounts a on a.id = l.account_id where l.entry_id = v_e and a.system_key = 'inventory'),
    'lines', (select count(*) from public.journal_lines l where l.entry_id = v_e));
end $$;

create or replace function tests.sv_acct(p_company uuid, p_code text)
returns uuid language sql as $$ select id from public.accounts where company_id = p_company and code = p_code $$;

-- ------------------------------------------------------------------ 01 permissions and the seeded reasons
create or replace function tests.test_sv_01_permissions_and_seeds()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv01@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; v_d uuid;
begin
  -- the overridable permission: the owner switches the storekeeper's posting off (role_override_set); preparing stays, and his post is really refused
  v_d := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(tests.tr_k(r, 'a'), tests.tr_k(r, 'piece'), 1))));
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'storekeeper', 'inventory.voucher.post', false);
  e := tests.sv_perr(r, 'km_u', v_d);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.voucher.post')), 'the override really refuses the storekeeper''s post');
  return next ok(tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(tests.tr_k(r, 'a'), tests.tr_k(r, 'piece'), 1)))) is not null, '... while preparing a draft still works');
  e := null;
  perform tests.as_postgres();
  return next is((select string_agg(role_code, ',' order by role_code collate "C") from public.role_permissions where permission = 'inventory.voucher'),
                 'accountant,branch_manager,owner,storekeeper', 'inventory.voucher (prepare): owner, branch manager, storekeeper, accountant');
  return next is((select string_agg(role_code, ',' order by role_code collate "C") from public.role_permissions where permission = 'inventory.voucher.post'),
                 'accountant,branch_manager,owner,storekeeper', 'inventory.voucher.post: the same four (O28: the storekeeper posts too)');
  return next is((select count(*)::int from public.role_permissions where permission like 'inventory.voucher%' and role_code in ('cashier', 'hr', 'external_accountant')), 0,
                 'no voucher permission for cashier, hr, external accountant');
  -- the seeds: six reasons per company, mapped to the T002 chart where an obviously right account exists
  return next is((select count(*)::int from public.stock_voucher_reasons where company_id = c), 6, 'a new company is seeded with six reasons (at commit; here fired by SET CONSTRAINTS)');
  return next is((select string_agg(r2.direction || ':' || r2.name_ar || ':' || coalesce(a.code, '-'), ' | ' order by r2.direction collate "C", r2.name_ar collate "C")
                    from public.stock_voucher_reasons r2 left join public.accounts a on a.id = r2.account_id where r2.company_id = c),
                 'issue:أخرى:5113 | issue:استخدام داخلي:- | issue:عينات وهدايا:5311 | receipt:أخرى:5114 | receipt:إضافة بلا فاتورة:- | receipt:فائض وتسوية:5114',
                 'issue: internal use unmapped, other 5113 (inventory adjustments), samples and gifts 5311 (advertising); receipt: without invoice unmapped, surplus 5114, other 5114');
  return next is((select bool_and(is_active) from public.stock_voucher_reasons where company_id = c), true, 'all seeded reasons are active');
  perform private.seed_stock_voucher_reasons(c);
  return next is((select count(*)::int from public.stock_voucher_reasons where company_id = c), 6, 'seeding again changes nothing (a company with reasons is never seeded)');
  -- a company whose chart lacks the accounts: the seeds stay unmapped, the company still gets its reasons
  perform tests.as_postgres();
  delete from public.stock_voucher_line_costs where company_id = c;
  delete from public.stock_voucher_lines where company_id = c;
  delete from public.stock_vouchers where company_id = c;
  update public.accounts set is_active = false where company_id = c and code in ('5113', '5114', '5311');
  delete from public.stock_voucher_reasons where company_id = c;
  perform private.seed_stock_voucher_reasons(c);
  return next is((select count(*)::int from public.stock_voucher_reasons where company_id = c and account_id is null), 6, 'an inactive account is never mapped by the seed: all six unmapped');
  perform tests.as_postgres();
  update public.accounts set is_active = true where company_id = c and code in ('5113', '5114', '5311');
  delete from public.stock_voucher_reasons where company_id = c;
  perform private.seed_stock_voucher_reasons(c);
  return next is((select count(*)::int from public.stock_voucher_reasons where company_id = c and account_id is not null), 4, 'with the accounts usable again the same seed maps four of the six');
  e := tests.sv_rerr(r, 'user', format($q$select public.role_override_set(%L, 'owner', 'inventory.voucher.post', false)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"role","code":"invalid"}]'::jsonb, 'the override never targets the owner');
  e := tests.sv_rerr(r, 'user', format($q$select public.role_override_set(%L, 'storekeeper', 'inventory.voucher', false)$q$, c));
  return next is(e -> 'detail' -> 'errors', '[{"field":"permission","code":"invalid"}]'::jsonb, 'preparing (inventory.voucher) is not overridable');
  e := tests.sv_rerr(r, 'user', format($q$select public.role_override_set(%L, 'cashier', 'inventory.voucher.post', true)$q$, c));
  return next is(e, null::jsonb, 'inventory.voucher.post can be granted to any role but the owner (a cashier here)');
end $$;

-- ------------------------------------------------------------------ 02 reason_upsert and reason_list
create or replace function tests.test_sv_02_reasons()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv02@x.test'); c uuid := tests.tr_k(r, 'company'); e jsonb; x jsonb; v_id uuid; v_other jsonb; v_oc uuid; v_oa uuid;
  v_u text := format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{}');
begin
  -- who manages: owner and accountant (accounting.settings.manage); the storekeeper and the branch manager do not
  e := tests.sv_rerr(r, 'km_u', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"issue","name_ar":"س"}'));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'accounting.settings.manage')), 'a storekeeper cannot manage reasons');
  e := tests.sv_rerr(r, 'mgr_u', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"issue","name_ar":"س"}'));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a branch manager cannot manage reasons');
  e := tests.sv_rerr(r, 'cash_u', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"issue","name_ar":"س"}'));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot manage reasons');
  x := tests.sv_rd(r, 'acc_u', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c,
         jsonb_build_object('direction', 'issue', 'name_ar', 'تالف في النقل', 'name_en', 'Transit damage', 'account_id', tests.sv_acct(c, '5113'))));
  v_id := (x ->> 'id')::uuid;
  return next is(x - 'id', jsonb_build_object('direction', 'issue', 'name_ar', 'تالف في النقل', 'name_en', 'Transit damage', 'account_id', tests.sv_acct(c, '5113'), 'is_active', true, 'created', true),
                 'an accountant creates a reason mapped to 5113');
  x := tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', v_id, 'name_ar', 'تالف أثناء النقل')));
  return next is(x ->> 'created', 'false', 'the owner renames it');
  return next is(x ->> 'account_id', tests.sv_acct(c, '5113')::text, '... an absent key keeps the account');
  x := tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', v_id, 'account_id', null)));
  return next is(x -> 'account_id', 'null'::jsonb, '... account_id null clears the mapping');
  x := tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', v_id, 'is_active', false, 'account_id', tests.sv_acct(c, '5223'))));
  return next is(x ->> 'is_active', 'false', '... deactivated, and mapped to an operating expense (5223)');
  -- validation
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '[]'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'not an object: reason/invalid');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"foo":1,"name_ar":"س"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"foo","code":"unknown"}]'::jsonb, 'an unknown key');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"id":"zz"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"id","code":"invalid"}]'::jsonb, 'id/invalid');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', gen_random_uuid(), 'name_ar', 'س')));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown id: NOT_FOUND');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"name_ar":"س"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"direction","code":"required"}]'::jsonb, 'a new reason needs its direction');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"x","name_ar":"س"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"direction","code":"invalid"}]'::jsonb, 'direction/invalid');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', v_id, 'direction', 'receipt')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"direction","code":"immutable"}]'::jsonb, 'the direction never changes');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"issue"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_ar","code":"required"}]'::jsonb, 'a new reason needs its name');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('direction', 'issue', 'name_ar', repeat('س', 81))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"name_ar","code":"invalid"}]'::jsonb, 'a name over 80 characters');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"issue","name_ar":"س","is_active":"yes"}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"is_active","code":"invalid"}]'::jsonb, 'is_active/invalid');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"issue","name_ar":"استخدام داخلي"}'));
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'name_ar')), 'the name is unique per direction: DUPLICATE');
  x := tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, '{"direction":"receipt","name_ar":"استخدام داخلي"}'));
  return next is(x ->> 'created', 'true', '... but the same name is fine in the other direction');
  -- the account: every refusal
  perform tests.as_postgres();
  select id into v_oc from public.companies where id <> c limit 1;
  v_other := tests.sv_new('sv02o@x.test');
  v_oa := (select id from public.accounts where company_id = tests.tr_k(v_other, 'company') and code = '5113');
  for x in select * from jsonb_array_elements(jsonb_build_array(
      jsonb_build_object('id', tests.sv_acct(c, '522'), 'code', 'group'),
      jsonb_build_object('id', tests.sv_acct(c, '1141'), 'code', 'control'),
      jsonb_build_object('id', tests.sv_acct(c, '1111'), 'code', 'cash_box'),
      jsonb_build_object('id', tests.sv_acct(c, '1154'), 'code', 'system_account'),
      jsonb_build_object('id', tests.sv_acct(c, '1142'), 'code', 'system_account'),
      jsonb_build_object('id', tests.sv_acct(c, '3212'), 'code', 'system_account'),
      jsonb_build_object('id', tests.sv_acct(c, '4111'), 'code', 'system_account'),
      jsonb_build_object('id', tests.sv_acct(c, '5111'), 'code', 'system_account'),
      jsonb_build_object('id', tests.sv_acct(c, '1151'), 'code', 'system_account'),
      jsonb_build_object('id', v_oa, 'code', 'not_found'),
      jsonb_build_object('id', gen_random_uuid(), 'code', 'not_found'),
      jsonb_build_object('id', 'zz', 'code', 'invalid'))) loop
    e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c,
           jsonb_build_object('direction', 'issue', 'name_ar', 'ع' || (x ->> 'code'), 'account_id', x -> 'id')));
    return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'account_id', 'code', x ->> 'code')), 'the account is refused: ' || (x ->> 'code') || ' (a foreign company''s account is not_found)');
  end loop;
  -- S14 (closing round): only sales revenue is out; a keyless revenue account (service / other income) is allowed
  x := tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c,
         jsonb_build_object('direction', 'issue', 'name_ar', 'إيراد خدمات', 'account_id', tests.sv_acct(c, '4112'))));
  return next is(x ->> 'id' is not null, true, 'a keyless revenue account (4112) is accepted as a reason account');
  x := tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c,
         jsonb_build_object('direction', 'receipt', 'name_ar', 'إيراد آخر', 'account_id', tests.sv_acct(c, '4213'))));
  return next is(x ->> 'id' is not null, true, 'a keyless revenue account (4213) is accepted too');
  -- m-6: a keyless account that account_mappings points a protected role at is refused
  perform tests.as_postgres();
  insert into public.account_mappings (company_id, key, account_id) values (c, 'zz_test_role', tests.sv_acct(c, '4213'));
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c,
         jsonb_build_object('direction', 'issue', 'name_ar', 'مربوط بدور', 'account_id', tests.sv_acct(c, '4213'))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"account_id","code":"system_account"}]'::jsonb, 'an account that account_mappings points a protected role at is refused: system_account');
  perform tests.as_postgres();
  delete from public.account_mappings where company_id = c and key = 'zz_test_role';
  delete from public.stock_voucher_reasons where company_id = c and name_ar in ('إيراد خدمات', 'إيراد آخر');
  perform tests.as_postgres();
  update public.accounts set currency = 'USD' where company_id = c and code = '5223';
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('direction', 'issue', 'name_ar', 'دولار', 'account_id', tests.sv_acct(c, '5223'))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"account_id","code":"currency"}]'::jsonb, 'a USD account is refused: the entry is in SDG');
  perform tests.as_postgres();
  update public.accounts set currency = 'SDG', is_active = false where company_id = c and code = '5223';
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('direction', 'issue', 'name_ar', 'معطل', 'account_id', tests.sv_acct(c, '5223'))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"account_id","code":"inactive"}]'::jsonb, 'an inactive account is refused');
  -- reads
  x := tests.sv_rd(r, 'km_u', format('select public.stock_voucher_reason_list(%L)', c));
  return next is(jsonb_array_length(x -> 'reasons'), 8, 'the storekeeper reads the reasons (six seeded and two added above)');
  return next is((select bool_or(e2 ? 'account_id' or e2 ? 'account_code') from jsonb_array_elements(x -> 'reasons') e2), false, '... without any account key');
  return next is((select string_agg(e2 ->> 'name_ar' || ':' || (e2 ->> 'usable'), ',' order by e2 ->> 'name_ar' collate "C") from jsonb_array_elements(x -> 'reasons') e2 where e2 ->> 'direction' = 'issue'),
                 'أخرى:true,استخدام داخلي:false,تالف أثناء النقل:false,عينات وهدايا:true', '... with usable: mapped and passing the account check (an inactive account is not usable)');
  x := tests.sv_rd(r, 'acc_u', format('select public.stock_voucher_reason_list(%L, %L::jsonb)', c, '{"direction":"receipt","active_only":true}'));
  return next is(jsonb_array_length(x -> 'reasons'), 4, 'the accountant filters by direction');
  return next is((select string_agg(e2 ->> 'account_code', ',' order by e2 ->> 'name_ar' collate "C") from jsonb_array_elements(x -> 'reasons') e2 where e2 ->> 'account_code' is not null), '5114,5114', '... and sees the account code and name');
  e := tests.sv_rerr(r, 'cash_u', format('select public.stock_voucher_reason_list(%L)', c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot read the reasons');
  -- RLS on the table: the storekeeper and the accountant read it, the cashier and another company do not
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_voucher_reasons), 8, 'RLS: a storekeeper reads the reasons of his company only');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is((select count(*)::int from public.stock_voucher_reasons), 0, 'RLS: a cashier reads none');
  perform tests.as_user(tests.tr_k(v_other, 'user'));
  return next is((select count(*)::int from public.stock_voucher_reasons where company_id = c), 0, 'RLS: another company reads none of them');
  perform tests.as_user(tests.tr_k(r, 'user'));
  return next throws_ok(format($q$insert into public.stock_voucher_reasons (company_id, direction, name_ar) values (%L, 'issue', 'x')$q$, c), '42501', null, 'no direct write grant');
end $$;

-- ------------------------------------------------------------------ 03 issue: draft, post, money, no cost in what a storekeeper sees
create or replace function tests.test_sv_03_issue_happy()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv03@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  d jsonb; res jsonb; x uuid; y uuid; v_e uuid; v_ev jsonb;
begin
  perform tests.tr_stock_a(r);
  d := tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2.5, '{"note":"للمعرض"}'::jsonb)), '{"note":"صرف للصيانة"}'::jsonb));
  x := (d ->> 'id')::uuid;
  return next is(d ->> 'status', 'draft', 'a storekeeper saves an issue draft (inventory.voucher + the warehouse''s branch)');
  return next ok(d ->> 'number' ~ '^ISS-MAIN-[0-9]{6}$', '... numbered ISS-MAIN-nnnnnn');
  return next is(d ->> 'direction', 'issue', '... direction issue');
  return next is(d -> 'lines' -> 0 ->> 'base_qty', '2.500000', '... the line in base units');
  return next is(tests.tr_bal(c, w, a), 12.5::numeric, 'a draft moves no stock');
  return next is(tests.sv_entry(c, x), null::uuid, '... and posts no entry');
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'status', 'posted', 'the storekeeper posts it himself (O28: no approval)');
  return next is(res ->> 'number', d ->> 'number', '... the same number');
  return next is(res -> 'warnings', '[]'::jsonb, '... no warning');
  return next is(tests.tr_bal(c, w, a), 10::numeric, 'the balance is 12.5 - 2.5 = 10');
  v_e := tests.sv_entry(c, x);
  return next is(res ->> 'entry_id', v_e::text, 'the result names the entry');
  return next is(tests.ib_lines(v_e), '5113:D:39.42:MAIN 1141:C:39.42:MAIN', 'ONE entry: Dr the reason''s account 5113 / Cr inventory 1141 = the engine''s 39.42');
  return next is(tests.sv_money(c, x), jsonb_build_object('moves', 1, 'engine', 39.42, 'stored', 39.42, 'inv', 39.42, 'lines', 2), 'one manual_issue move; the entry, the move cost and the stored line cost agree');
  perform tests.as_postgres();
  return next is((select m.move_type || ':' || m.qty::text || ':' || (m.source_line_id is not null)::text from public.stock_moves m where m.source_type = 'stock_voucher' and m.source_id = x),
                 'manual_issue:-2.500000:true', 'the move is manual_issue, outbound, in base units, with its document line');
  return next is((select status || ':' || direction || ':' || (posted_by is not null)::text from public.stock_vouchers where id = x), 'posted:issue:true', 'the stored header');
  return next is(tests.stk_value(c), 157.68::numeric, 'the stock value: 197.10 - 39.42');
  return query select * from tests.stk_ties(c, 'issue: ');
  -- cost confidentiality of every answer the storekeeper got
  return next is(tests.ad_has_amount(d, array[39.42, 15.768]), false, 'no cost in the save result');
  return next is(tests.ad_has_amount(res, array[39.42, 15.768]), false, 'no cost in the post result');
  return next ok(not (res ? 'total_cost'), '... no total_cost key');
  v_ev := tests.ad_audit(c, 'stock_voucher_post', x);
  return next is(tests.ad_has_amount(v_ev, array[39.42]), false, 'no cost in the post audit event');
  return next is(v_ev ->> 'direction', 'issue', '... which names the direction');
  perform tests.as_postgres();
  return next is((select count(*)::int from audit.log where company_id = c and record_id in (select id from public.stock_voucher_line_costs where voucher_id = x)
                     and (coalesce(new_data, '{}'::jsonb) ? 'cost_amount' or coalesce(new_data, '{}'::jsonb) ? 'unit_cost_base' or coalesce(old_data, '{}'::jsonb) ? 'cost_amount')), 0,
                 'audit_strip: no cost key in the audit rows of the cost table');
  -- the accountant (inventory.cost.view) posts one too and sees the amount
  y := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  res := tests.sv_post(r, 'acc_u', y);
  return next is(res ->> 'total_cost', '15.77', 'the accountant posts and gets total_cost 15.77 = round(1 x 15.768, 2)');
  return next is(tests.ib_lines(tests.sv_entry(c, y)), '5113:D:15.77:MAIN 1141:C:15.77:MAIN', '... the entry carries it');
  return query select * from tests.stk_ties(c, 'issue 2: ');
end $$;

-- ------------------------------------------------------------------ 04 the reason decides the account; a reason that cannot post refuses clearly
create or replace function tests.test_sv_04_reason_account()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv04@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece'); w text;
  x uuid; e jsonb; res jsonb; v_gift uuid := tests.tr_k(r, 'ri_gift'); y uuid;
begin
  perform tests.tr_stock_a(r);
  -- seeded and mapped: samples and gifts go to 5311
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_gift', jsonb_build_array(tests.sv_l(a, p, 1))));
  res := tests.sv_post(r, 'km_u', x);
  return next is(tests.ib_lines(tests.sv_entry(c, x)), '5311:D:15.77:MAIN 1141:C:15.77:MAIN', 'a reason mapped to 5311 debits 5311');
  -- unmapped: internal use
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_int', jsonb_build_array(tests.sv_l(a, p, 1))));
  w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', y);
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason_id', 'code', 'account_not_mapped')))),
                 'a reason without a mapped account cannot post: reason_id/account_not_mapped');
  return next is(tests.tr_written(c), w, '... nothing written');
  return next is(tests.sv_status(y), 'draft', '... the draft is still a draft');
  -- the owner / accountant maps it; now it posts
  perform tests.sv_rd(r, 'acc_u', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', tests.tr_k(r, 'ri_int'), 'account_id', tests.sv_acct(c, '5223'))));
  res := tests.sv_post(r, 'km_u', y);
  return next is(tests.ib_lines(tests.sv_entry(c, y)), '5223:D:15.77:MAIN 1141:C:15.77:MAIN', 'mapped to 5223 (electricity and water): the entry debits it');
  -- an account that stopped being usable after the mapping
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_int', jsonb_build_array(tests.sv_l(a, p, 1))));
  perform tests.as_postgres();
  update public.accounts set is_active = false where company_id = c and code = '5223';
  w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', y);
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"account_invalid"}]'::jsonb, 'the account was deactivated: reason_id/account_invalid');
  return next is(tests.tr_written(c), w, '... nothing written');
  -- N-2 (post time): an account that was fine when mapped, then a protected role was mapped onto it
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_gift', jsonb_build_array(tests.sv_l(a, p, 1))));
  perform tests.as_postgres();
  insert into public.account_mappings (company_id, key, account_id) values (c, 'zz_test_role', tests.sv_acct(c, '5311'));
  w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', y);
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"account_invalid"}]'::jsonb, 'an account that became protected after the mapping: the post says reason_id/account_invalid');
  return next is(tests.tr_written(c), w, '... nothing written');
  perform tests.as_postgres();
  delete from public.account_mappings where company_id = c and key = 'zz_test_role';
  -- the reason itself deactivated
  perform tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', v_gift, 'is_active', false)));
  x := null;
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_gift', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"inactive"}]'::jsonb, 'a draft with an inactive reason: reason_id/inactive');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"wrong_direction"}]'::jsonb, 'a receipt reason on an issue: reason_id/wrong_direction');
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  perform tests.sv_rd(r, 'user', format('select public.stock_voucher_reason_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', tests.tr_k(r, 'ri_loss'), 'is_active', false)));
  e := tests.sv_perr(r, 'km_u', y);
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"inactive"}]'::jsonb, 'a reason deactivated after the draft: the post says reason_id/inactive');
end $$;

-- ------------------------------------------------------------------ 05 receipt: the average by default, an explicit cost for the accountant
create or replace function tests.test_sv_05_receipt_cost()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv05@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton'); x uuid; y uuid; res jsonb; v_e uuid; g jsonb;
begin
  perform tests.tr_stock_a(r);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 2))));
  return next ok((select number from public.stock_vouchers where id = x) ~ '^ADD-MAIN-[0-9]{6}$', 'a receipt is numbered ADD-MAIN-nnnnnn');
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'status', 'posted', 'the storekeeper posts a receipt of a costed item without a cost (the current average applies)');
  v_e := tests.sv_entry(c, x);
  return next is(tests.ib_lines(v_e), '1141:D:31.54:MAIN 5114:C:31.54:MAIN', 'Dr inventory 1141 / Cr the reason''s account 5114 = round(2 x 15.768, 2)');
  return next is(tests.sv_money(c, x), jsonb_build_object('moves', 1, 'engine', 31.54, 'stored', 31.54, 'inv', 31.54, 'lines', 2), 'the entry is exactly the engine''s cost_amount');
  return next is(tests.tr_bal(c, w, a), 14.5::numeric, 'the balance is 12.5 + 2');
  return next is(tests.stk_value(c), 228.64::numeric, 'the value is 197.10 + 31.54');
  perform tests.as_postgres();
  return next is((select string_agg(m.move_type || ':' || m.qty::text, ',') from public.stock_moves m where m.source_type = 'stock_voucher' and m.source_id = x), 'manual_receipt:2.000000', 'the move is manual_receipt, inbound');
  return query select * from tests.stk_ties(c, 'receipt average: ');
  -- an explicit cost by the accountant: 24 per carton of 12 pieces
  y := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(bi, k, 1, '{"unit_cost":24}'::jsonb))));
  g := tests.sv_get(r, 'acc_u', y);
  return next is(g -> 'lines' -> 0 ->> 'unit_cost', '24', 'the accountant reads his explicit cost back (per entered unit)');
  res := tests.sv_post(r, 'acc_u', y);
  return next is(tests.ib_lines(tests.sv_entry(c, y)), '1141:D:24:MAIN 5114:C:24:MAIN', 'one carton at 24 posts 24.00 (2 per piece x 12)');
  return next is(tests.tr_bal(c, w, bi), 12::numeric, 'the stock is 12 pieces');
  perform tests.as_postgres();
  return next is((select ic.avg_cost_base::text || ':' || ic.stock_value_base::text from public.item_costs ic where ic.item_id = bi), '2.0000000000:24.00', 'the item average is 2 per piece, value 24.00');
  return next is((select k.unit_cost_base::text || ':' || k.cost_amount::text from public.stock_voucher_line_costs k where k.voucher_id = y), '2.0000000000:24.00', 'the cost table keeps the cost per base unit and the posted amount');
  g := tests.sv_get(r, 'acc_u', y);
  return next is(g -> 'lines' -> 0 ->> 'cost_amount', '24.00', 'the posted line shows its cost_amount to the accountant');
  return next is(g ->> 'total_cost', '24.00', '... and the voucher its total_cost');
  return query select * from tests.stk_ties(c, 'receipt explicit: ');
  -- zero is a stated cost
  x := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(tests.tr_k(r, 'ci'), p, 3, '{"unit_cost":0}'::jsonb))));
  res := tests.sv_post(r, 'acc_u', x);
  return next is(res ->> 'status', 'posted', 'an explicit cost of 0 posts');
  return next is(tests.sv_entry(c, x), null::uuid, '... with no value there is no entry');
  return next is(res -> 'entry_id', 'null'::jsonb, '... entry_id null');
end $$;

-- ------------------------------------------------------------------ 06 O27: who may set a cost, and the item with no known cost
create or replace function tests.test_sv_06_cost_permission()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv06@x.test'); c uuid := tests.tr_k(r, 'company'); bi uuid := tests.tr_k(r, 'bi'); ci uuid := tests.tr_k(r, 'ci'); p uuid := tests.tr_k(r, 'piece');
  e jsonb; x uuid; y uuid; res jsonb; w text; g jsonb; v_n9 uuid;
begin
  -- a storekeeper cannot set a cost
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 3, '{"unit_cost":5}'::jsonb))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.cost.view')), 'a member without inventory.cost.view cannot send unit_cost');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 3, '{"unit_cost":0}'::jsonb))));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... not even 0');
  -- two items with no known cost: neither line can post
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 3), tests.sv_l(bi, p, 2))));
  w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e, jsonb_build_object('code', 'VALIDATION_FAILED', 'detail', jsonb_build_object('errors', jsonb_build_array(
                   jsonb_build_object('line', 1, 'field', 'unit_cost', 'code', 'cost_required', 'item_id', ci),
                   jsonb_build_object('line', 2, 'field', 'unit_cost', 'code', 'cost_required', 'item_id', bi)))),
                 'an item with no known cost and no cost on the line cannot post: unit_cost/cost_required, naming every line');
  return next is(tests.tr_written(c), w, '... nothing written');
  e := tests.sv_perr(r, 'user', x);
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'cost_required', 'the same for the owner (a holder of the permission): he must state the cost');
  -- the accountant states the cost of the first line only
  y := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 3, '{"unit_cost":5.5}'::jsonb), tests.sv_l(bi, p, 2))));
  e := tests.sv_perr(r, 'acc_u', y);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('line', 2, 'field', 'unit_cost', 'code', 'cost_required', 'item_id', bi)), 'only the line without a cost is named');
  -- the storekeeper cannot edit a draft that holds explicit costs (his editor never shows them)
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 4)), jsonb_build_object('id', y)));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.cost.view')), 'editing a draft with explicit costs needs inventory.cost.view');
  g := tests.sv_get(r, 'km_u', y);
  return next is(tests.ad_has_amount(g, array[5.5, 11]), false, 'the storekeeper''s read of that draft shows no cost');
  return next ok(not (g -> 'lines' -> 0 ? 'unit_cost') and not (g -> 'lines' -> 0 ? 'cost_amount'), '... no cost key at all');
  -- the accountant completes it; the storekeeper posts it: the costs on the lines are enough
  y := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 3, '{"unit_cost":5.5}'::jsonb), tests.sv_l(bi, p, 2, '{"unit_cost":1.25}'::jsonb)),
                                           jsonb_build_object('id', y)));
  res := tests.sv_post(r, 'km_u', y);
  return next is(res ->> 'status', 'posted', 'a storekeeper posts a draft whose lines carry the accountant''s costs');
  return next is(tests.ib_lines(tests.sv_entry(c, y)), '1141:D:19:MAIN 5114:C:19:MAIN', 'Dr 1141 / Cr 5114 = 3 x 5.5 + 2 x 1.25 = 19.00');
  return next ok(not (res ? 'total_cost'), '... and his result shows no total');
  -- a second line of the same item benefits from an earlier line's explicit cost (lines post in order)
  v_n9 := tests.stk_item(c, tests.tr_k(r, 'user'), p, 'N9');
  x := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(v_n9, p, 2, '{"unit_cost":4}'::jsonb), tests.sv_l(v_n9, p, 1))));
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'status', 'posted', 'a later line of an item with no known cost posts when an earlier line of the same document states its cost');
  return next is(tests.ib_lines(tests.sv_entry(c, x)), '1141:D:12:MAIN 5114:C:12:MAIN', '... the second line at the average the first created: 2 x 4 + 1 x 4 = 12');
  -- an item that has moved is known
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1))));
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'status', 'posted', 'after the first receipt the item has a cost: the storekeeper receives it at the average');
  return next is(tests.ib_lines(tests.sv_entry(c, x)), '1141:D:5.5:MAIN 5114:C:5.5:MAIN', '... 5.50');
  return query select * from tests.stk_ties(c, 'cost rules: ');
  -- a line with a bad cost
  e := tests.sv_serr(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(ci, p, 1, '{"unit_cost":-1}'::jsonb), tests.sv_l(ci, p, 1, '{"unit_cost":"abc"}'::jsonb),
                                                    tests.sv_l(ci, p, 1, '{"unit_cost":1.1234567}'::jsonb))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_cost","code":"invalid"},{"line":2,"field":"unit_cost","code":"invalid"},{"line":3,"field":"unit_cost","code":"invalid"}]'::jsonb, 'unit_cost: not negative, a number, at most 6 decimals');
  e := tests.sv_serr(r, 'acc_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(ci, p, 1, '{"unit_cost":3}'::jsonb))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_cost","code":"not_allowed"}]'::jsonb, 'an issue line takes no cost');
end $$;

-- ------------------------------------------------------------------ 07 batches: FEFO issue, explicit batch, receipt with batch number and expiry
create or replace function tests.test_sv_07_batches()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv07@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); t uuid := tests.tr_k(r, 't'); w uuid := tests.tr_k(r, 'w');
  p uuid := tests.tr_k(r, 'piece'); v_e1 uuid; v_e2 uuid; x uuid; res jsonb; e jsonb; v_n uuid; v_today date := tests.jv_today(); g jsonb; v_w text;
begin
  v_e1 := tests.stk_batch(c, t, 'EARLY', v_today + 5);
  v_e2 := tests.stk_batch(c, t, 'LATE', v_today + 40);
  perform tests.tr_stock(r, 'w', 't', 3, 3.3333, v_e1);
  perform tests.tr_stock(r, 'w', 't', 5, 3.3333, v_e2);
  -- an issue of a tracked item without a batch is allocated FEFO at post
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 6))));
  res := tests.sv_post(r, 'km_u', x);
  return next is((select jsonb_agg(b -> 'batch_id' order by ordinality) from jsonb_array_elements(res -> 'batches') with ordinality b(b, ordinality)), jsonb_build_array(v_e1, v_e2), 'FEFO: the earliest expiry first, then the next batch');
  return next is((select string_agg((b ->> 'base_qty'), ',' order by ordinality) from jsonb_array_elements(res -> 'batches') with ordinality b(b, ordinality)), '3.000000,3.000000', '... 3 from each');
  return next is(tests.tr_bal(c, w, t, v_e1) || '/' || tests.tr_bal(c, w, t, v_e2), '0.000000/2.000000', 'the balances: EARLY 0, LATE 2');
  return next is(tests.sv_money(c, x) ->> 'moves', '2', 'two manual_issue moves, both referring to the one document line');
  perform tests.as_postgres();
  return next is((select count(distinct source_line_id)::int from public.stock_moves where source_type = 'stock_voucher' and source_id = x), 1, '... of the same line');
  return next is((tests.sv_money(c, x) ->> 'engine')::numeric, (tests.sv_money(c, x) ->> 'inv')::numeric, 'the entry is exactly the sum of the engine''s amounts');
  g := tests.sv_get(r, 'km_u', x);
  return next is(jsonb_array_length(g -> 'lines' -> 0 -> 'batches'), 2, 'get shows the batches of the posted line');
  return next is(g -> 'lines' -> 0 -> 'batches' -> 0 ->> 'batch_no', 'EARLY', '... with their numbers, earliest expiry first');
  return query select * from tests.stk_ties(c, 'FEFO: ');
  -- an explicit batch
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 1, jsonb_build_object('batch_id', v_e2)))));
  res := tests.sv_post(r, 'km_u', x);
  return next is(tests.tr_bal(c, w, t, v_e2), 1::numeric, 'an explicit batch leaves from that batch');
  -- FEFO shortage: allow_negative_stock = false and more than the batches hold: INSUFFICIENT_STOCK, nothing written
  perform tests.stk_neg_off(c);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 50))));
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e ->> 'code', 'INSUFFICIENT_STOCK', 'FEFO: more than the batches hold with allow_negative_stock = false: INSUFFICIENT_STOCK');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  perform tests.stk_neg_off(c, 'true');
  -- the issue validation
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(
         tests.sv_l(a, p, 1, jsonb_build_object('batch_id', v_e1)),                                  -- 1 not tracked
         tests.sv_l(t, p, 1, jsonb_build_object('batch_id', gen_random_uuid())),                     -- 2 not found
         tests.sv_l(t, p, 1, '{"batch_id":"zz"}'::jsonb),                                            -- 3 invalid
         tests.sv_l(t, p, 1, '{"batch_no":"X"}'::jsonb),                                             -- 4 a batch number on an issue
         tests.sv_l(t, p, 1, '{"expiry_date":"2030-01-01"}'::jsonb))));                              -- 5 an expiry on an issue
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_tracked"},{"line":2,"field":"batch_id","code":"not_found"},{"line":3,"field":"batch_id","code":"invalid"},
                  {"line":4,"field":"batch_no","code":"not_allowed"},{"line":5,"field":"expiry_date","code":"not_allowed"}]'::jsonb, 'issue lines: batch_id not_tracked / not_found / invalid, batch_no and expiry_date not_allowed');
  -- the receipt of a tracked item: batch number and expiry date are required
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(
         tests.sv_l(t, p, 1),                                                                         -- 1 neither
         tests.sv_l(t, p, 1, '{"batch_no":"N1"}'::jsonb),                                            -- 2 no expiry
         tests.sv_l(t, p, 1, '{"batch_no":"N1","expiry_date":"2030-13-45"}'::jsonb),                 -- 3 bad expiry
         tests.sv_l(t, p, 1, '{"batch_no":"  ","expiry_date":"2030-01-01"}'::jsonb),                 -- 4 blank number
         tests.sv_l(t, p, 1, jsonb_build_object('batch_no', 'LATE', 'expiry_date', v_today + 41)),   -- 5 an existing batch with another expiry
         tests.sv_l(t, p, 1, jsonb_build_object('batch_no', 'NEWX', 'expiry_date', v_today + 90)),
         tests.sv_l(t, p, 1, jsonb_build_object('batch_no', 'NEWX', 'expiry_date', v_today + 91)),   -- 7 the same new number twice with two dates
         tests.sv_l(a, p, 1, '{"batch_no":"Q"}'::jsonb),                                              -- 8 not tracked
         tests.sv_l(a, p, 1, '{"expiry_date":"2030-01-01"}'::jsonb),                                  -- 9 not tracked
         tests.sv_l(t, p, 1, jsonb_build_object('batch_id', v_e1, 'batch_no', 'N2', 'expiry_date', v_today + 1)))));   -- 10 a batch id on a receipt
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_no","code":"BATCH_REQUIRED"},{"line":1,"field":"expiry_date","code":"required"},
                  {"line":2,"field":"expiry_date","code":"required"},{"line":3,"field":"expiry_date","code":"invalid"},{"line":4,"field":"batch_no","code":"invalid"},
                  {"line":5,"field":"expiry_date","code":"conflict"},{"line":7,"field":"expiry_date","code":"conflict"},{"line":8,"field":"batch_no","code":"not_tracked"},
                  {"line":9,"field":"expiry_date","code":"not_tracked"},{"line":10,"field":"batch_id","code":"not_allowed"}]'::jsonb,
                 'receipt lines: BATCH_REQUIRED, expiry_date required / invalid / conflict (existing batch, or twice in the document), not_tracked, batch_id not_allowed');
  -- a good receipt creates the batch at post, with the expiry
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(
         tests.sv_l(t, p, 4, jsonb_build_object('batch_no', ' FRESH ', 'expiry_date', v_today + 90)),
         tests.sv_l(t, p, 2, jsonb_build_object('batch_no', 'LATE', 'expiry_date', v_today + 40)))));
  perform tests.as_postgres();
  return next is((select count(*)::int from public.batches where company_id = c and item_id = t and batch_no = 'FRESH'), 0, 'a draft creates no batch');
  res := tests.sv_post(r, 'km_u', x);
  perform tests.as_postgres();
  return next is((select expiry_date from public.batches where company_id = c and item_id = t and batch_no = 'FRESH'), v_today + 90, 'the post creates the batch with its expiry date (the number is trimmed)');
  return next is(tests.tr_bal(c, w, t, (select id from public.batches where company_id = c and item_id = t and batch_no = 'FRESH')), 4::numeric, '... holding the received quantity');
  return next is(tests.tr_bal(c, w, t, v_e2), 3::numeric, 'a receipt into an existing batch with the same expiry adds to it (1 + 2)');
  return query select * from tests.stk_ties(c, 'batch receipt: ');
  -- the expiry of the batch changes after the draft: the post refuses
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(t, p, 1, jsonb_build_object('batch_no', 'LATE', 'expiry_date', v_today + 40)))));
  perform tests.as_postgres();
  update public.batches set expiry_date = v_today + 41 where id = v_e2;
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"expiry_date","code":"conflict"}]'::jsonb, 'the batch''s expiry changed after the draft: expiry_date/conflict at post');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  -- expired_batch_policy = 'block': FEFO skips expired batches and refuses when only expired stock is left; naming the batch issues it (like a write-off)
  perform tests.as_postgres();
  update public.batches set expiry_date = v_today - 5 where company_id = c and item_id = t;
  update public.companies set settings = settings || '{"expired_batch_policy":"block"}'::jsonb where id = c;
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 1))));
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e ->> 'code', 'EXPIRED_BATCH', 'policy block: an issue with no batch and only expired stock: EXPIRED_BATCH (documented; name the batch)');
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(t, p, 1, jsonb_build_object('batch_id', v_e2)))));
  res := tests.sv_post(r, 'km_u', x);
  return next is(res ->> 'status', 'posted', '... naming the expired batch issues it under both policies');
  return next is(res -> 'warnings', '[]'::jsonb, '... without an EXPIRED_BATCH warning (manual_issue is not a sale)');
end $$;

-- ------------------------------------------------------------------ 08 stock, warehouse and period rules at post
create or replace function tests.test_sv_08_post_rules()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv08@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  x uuid; y uuid; e jsonb; res jsonb; v_w text; v_today date := tests.jv_today();
begin
  perform tests.tr_stock_a(r);
  -- allow_negative_stock = false: INSUFFICIENT_STOCK, nothing written
  perform tests.stk_neg_off(c);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 13))));
  return next ok(x is not null, 'allow_negative_stock = false: a draft for more than the stock is saved (stock is judged at post time)');
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_STOCK', 'detail', jsonb_build_object('item_id', a, 'warehouse_id', w, 'available', 12.5, 'requested', 13)),
                 'the engine''s INSUFFICIENT_STOCK passes through (quantities only)');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.sv_status(x), 'draft', '... the draft stays a draft');
  -- with the setting on (the default) the issue posts and warns
  perform tests.stk_neg_off(c, 'true');
  res := tests.sv_post(r, 'km_u', x);
  return next is(res -> 'warnings' -> 0 ->> 'code', 'NEGATIVE_STOCK', 'allow_negative_stock = true: the issue posts with the NEGATIVE_STOCK warning');
  return next is(res -> 'warnings' -> 0 ->> 'line', '1', '... naming the line');
  return next is(tests.tr_bal(c, w, a), -0.5::numeric, '... the balance is -0.5');
  return query select * from tests.stk_ties(c, 'negative: ');
  -- the warehouse: transit at draft, inactive at post
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'transit', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'transit', 'warehouse_id', tests.tr_k(r, 'transit'))), 'the transit warehouse is refused at draft');
  perform tests.tr_stock(r, 'w', 'a', 3, 10);
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  perform tests.as_postgres();
  update public.warehouses set is_active = false where id = w;
  e := tests.sv_perr(r, 'km_u', y);
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w)), 'the warehouse was deactivated after the draft: warehouse_id/inactive at post');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(jsonb_build_object('field', 'warehouse_id', 'code', 'inactive', 'warehouse_id', w)), '... and at draft');
  perform tests.as_postgres();
  update public.warehouses set is_active = true where id = w;
  -- a closed period
  update public.fiscal_periods set status = 'closed', closed_at = now() where company_id = c and start_date <= v_today and end_date >= v_today;
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', y);
  return next is(e, jsonb_build_object('code', 'PERIOD_CLOSED', 'detail', jsonb_build_object('date', v_today)), 'the period of today is closed: PERIOD_CLOSED');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.sv_status(y), 'draft', '... still a draft');
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 1))));
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e ->> 'code', 'PERIOD_CLOSED', 'a receipt too');
  return next is(tests.sv_cancel(r, 'km_u', y), null::jsonb, 'a cancel has no period check');
end $$;

-- ------------------------------------------------------------------ 09 R54 fractions per line
create or replace function tests.test_sv_09_fractions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv09@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton');
  e jsonb;
begin
  perform tests.as_postgres();
  update public.units set allows_fractions = false where id in (p, k);
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1.5))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"qty","code":"fraction_not_allowed"}]'::jsonb, 'a fraction of a unit that takes none: qty/fraction_not_allowed');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 0.5))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'fraction_not_allowed', 'a receipt too');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(bi, k, 1))));
  return next is(e, null::jsonb, 'a whole carton of a whole-only base is fine');
  perform tests.as_postgres();
  update public.units set allows_fractions = true where id = k;
  update public.item_units set factor = 12 where item_id = bi and unit_id = k;
  perform tests.as_postgres();
  update public.units set allows_fractions = false where id = p;
  update public.units set allows_fractions = true where id = k;
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(bi, k, 0.55))));
  return next is(e -> 'detail' -> 'errors' -> 0 ->> 'code', 'fraction_base_qty', 'R54: 0.55 carton = 6.6 pieces on a whole-only base: qty/fraction_base_qty');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(bi, k, 0.5))));
  return next is(e, null::jsonb, '... 0.5 carton = 6 pieces is whole: accepted');
end $$;

-- ------------------------------------------------------------------ 10 the draft validation, every code
create or replace function tests.test_sv_10_draft_validation()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv10@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton');
  e jsonb; v_s uuid; x uuid; v_w text; ol jsonb := tests.sv_l(a, p, 1);
begin
  perform tests.as_user(tests.tr_k(r, 'user'));
  v_s := (public.item_upsert(c, tests.inv_item('SRV1', p, '{"kind":"service"}'::jsonb)) ->> 'id')::uuid;
  e := tests.sv_serr(r, 'km_u', '[]'::jsonb);
  return next is(e -> 'detail' -> 'errors', '[{"field":"voucher","code":"invalid"}]'::jsonb, 'a payload that is not an object');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', '[]'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"invalid"}]'::jsonb, 'no lines');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', (select jsonb_agg(tests.sv_l(a, p, 0.001)) from generate_series(1, 201))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"lines","code":"too_many_lines","max":200}]'::jsonb, '201 lines: too_many_lines before any work');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(ol), '{"foo":1}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"foo","code":"unknown"}]'::jsonb, 'an unknown key');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(ol), '{"id":"zz"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"id","code":"invalid"}]'::jsonb, 'id/invalid');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(ol), '{"request_id":"zz"}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"invalid"}]'::jsonb, 'request_id/invalid');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(ol), jsonb_build_object('id', gen_random_uuid())));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown draft id: NOT_FOUND');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('warehouse_id', w, 'reason_id', tests.tr_k(r, 'ri_loss'), 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"direction","code":"required"}]'::jsonb, 'no direction');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'sideways', 'w', 'ri_loss', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"direction","code":"invalid"}]'::jsonb, 'direction/invalid');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'reason_id', tests.tr_k(r, 'ri_loss'), 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"required"}]'::jsonb, 'no warehouse');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', 'abc', 'reason_id', tests.tr_k(r, 'ri_loss'), 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"invalid"}]'::jsonb, 'warehouse_id/invalid');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', gen_random_uuid(), 'reason_id', tests.tr_k(r, 'ri_loss'), 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, 'warehouse_id/not_found');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', w, 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"required"}]'::jsonb, 'no reason');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', w, 'reason_id', 'zz', 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"invalid"}]'::jsonb, 'reason_id/invalid');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', w, 'reason_id', gen_random_uuid(), 'lines', jsonb_build_array(ol)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"not_found"}]'::jsonb, 'reason_id/not_found');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(ol), '{"note":12}'::jsonb));
  return next is(e -> 'detail' -> 'errors', '[{"field":"note","code":"invalid"}]'::jsonb, 'note/invalid');
  v_w := tests.tr_written(c);
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(
         tests.sv_l(a, p, 0),                                                         -- 1 qty
         tests.sv_l(a, k, 1),                                                         -- 2 the unit is not the item's
         tests.sv_l(v_s, p, 1),                                                       -- 3 a service
         tests.sv_l(gen_random_uuid(), p, 1),                                         -- 4 unknown item
         tests.sv_l(a, p, 1, '{"foo":1}'::jsonb),                                     -- 5 unknown key
         tests.sv_l(a, p, 1.1234567),                                                 -- 6 seven decimals
         tests.sv_l(a, p, -1),                                                        -- 7 negative
         jsonb_build_object('unit_id', p, 'qty', 1),                                  -- 8 no item
         jsonb_build_object('item_id', a, 'qty', 1),                                  -- 9 no unit: the base unit (valid)
         jsonb_build_object('item_id', a, 'unit_id', p),                              -- 10 no qty
         tests.sv_l(a, p, 1, '{"note":5}'::jsonb),                                    -- 11 note
         '5'::jsonb,                                                                  -- 12 not an object
         jsonb_build_object('item_id', 'zz', 'qty', 1),                               -- 13 bad item id
         jsonb_build_object('item_id', a, 'unit_id', 'zz', 'qty', 1))));              -- 14 bad unit id
  return next is(e -> 'detail' -> 'errors', jsonb_build_array(
    jsonb_build_object('line', 1, 'field', 'qty', 'code', 'invalid'), jsonb_build_object('line', 2, 'field', 'unit_id', 'code', 'not_found'),
    jsonb_build_object('line', 3, 'field', 'item_id', 'code', 'not_stock'), jsonb_build_object('line', 4, 'field', 'item_id', 'code', 'not_found'),
    jsonb_build_object('line', 5, 'field', 'foo', 'code', 'unknown'), jsonb_build_object('line', 6, 'field', 'qty', 'code', 'invalid'),
    jsonb_build_object('line', 7, 'field', 'qty', 'code', 'invalid'), jsonb_build_object('line', 8, 'field', 'item_id', 'code', 'required'),
    jsonb_build_object('line', 10, 'field', 'qty', 'code', 'invalid'), jsonb_build_object('line', 11, 'field', 'note', 'code', 'invalid'),
    jsonb_build_object('line', 12, 'field', 'line', 'code', 'invalid'), jsonb_build_object('line', 13, 'field', 'item_id', 'code', 'invalid'),
    jsonb_build_object('line', 14, 'field', 'unit_id', 'code', 'invalid')), 'every line error in line order, in one answer');
  return next is(tests.tr_written(c), v_w, '... and nothing written');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_vouchers where company_id = c), 0, 'no voucher and no number used by any refused save');
  -- the edit of a draft replaces header and lines; the direction never changes
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1), tests.sv_l(a, p, 2))));
  e := tests.sv_save(r, 'mgr_u', tests.sv_pl(r, 'issue', 'w', 'ri_gift', jsonb_build_array(tests.sv_l(a, p, 3)), jsonb_build_object('id', x, 'note', 'معدل')));
  return next is(e ->> 'created', 'false', 'a draft is edited by another member holding inventory.voucher (the branch manager)');
  return next is(jsonb_array_length(e -> 'lines'), 1, '... the lines are replaced');
  perform tests.as_postgres();
  return next is((select reason_id::text || ':' || note from public.stock_vouchers where id = x), tests.tr_k(r, 'ri_gift')::text || ':معدل', '... and the header');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 3)), jsonb_build_object('id', x)));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"direction","code":"immutable"}]'::jsonb, 'the direction of a draft never changes (direction/immutable; the receipt reason then also reports wrong_direction)');
  perform tests.sv_post(r, 'km_u', x);
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 3)), jsonb_build_object('id', x)));
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'a posted voucher cannot be edited: DOCUMENT_NOT_DRAFT');
end $$;

-- ------------------------------------------------------------------ 11 authorization: roles, branch scope, other companies
create or replace function tests.test_sv_11_scope()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv11@x.test'); o jsonb := tests.sv_new('sv11o@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece');
  x uuid; xb uuid; e jsonb; v_w text; oa uuid := tests.tr_k(o, 'a'); v_ot uuid := tests.tr_k(o, 't'); v_ob uuid;
begin
  perform tests.tr_stock_a(r);
  perform tests.tr_stock(r, 'wb', 'a', 5, 2);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  -- roles without the permission
  e := tests.sv_serr(r, 'cash_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.voucher')), 'a cashier cannot save a voucher');
  e := tests.sv_perr(r, 'cash_u', x);
  return next is(e, jsonb_build_object('code', 'INSUFFICIENT_PERMISSION', 'detail', jsonb_build_object('permission', 'inventory.voucher.post')), '... nor post one');
  e := tests.sv_cancel(r, 'cash_u', x);
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... nor cancel one');
  -- a branch-limited storekeeper (branch B) and a draft of the main branch
  e := tests.sv_serr(r, 'kb_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'the storekeeper of branch B cannot draft into the main branch''s warehouse');
  e := tests.sv_serr(r, 'kb_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('id', x)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor edit a main-branch draft');
  e := tests.sv_perr(r, 'kb_u', x);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor post it');
  e := tests.sv_cancel(r, 'kb_u', x);
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor cancel it');
  e := tests.sv_rerr(r, 'kb_u', format('select public.stock_voucher_get(%L, %L)', c, x));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', '... nor read it');
  xb := tests.sv_draft(r, 'kb_u', tests.sv_pl(r, 'issue', 'wb', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next ok(xb is not null, 'he drafts in his own branch');
  e := tests.sv_save(r, 'kb_u', tests.sv_pl(r, 'issue', 'wb', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('id', xb)));
  return next is(e ->> 'status', 'draft', '... edits it');
  e := tests.sv_serr(r, 'kb_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('id', xb)));
  return next is(e ->> 'code', 'BRANCH_OUT_OF_SCOPE', 'moving his draft into the main branch''s warehouse is refused');
  e := tests.sv_post(r, 'kb_u', xb);
  return next is(e ->> 'status', 'posted', 'and posts it himself');
  perform tests.as_postgres();
  return next is((select branch_id from public.stock_vouchers where id = xb), tests.tr_k(r, 'b'), '... in branch B');
  return next is((select b.code from public.journal_lines l join public.journal_entries en on en.id = l.entry_id join public.branches b on b.id = l.branch_id
                    where en.source_type = 'stock_voucher' and en.source_id = xb and l.credit > 0), 'B', '... and the entry lines are in branch B');
  -- the list shows the storekeeper of B his branch only
  e := tests.sv_list(r, 'kb_u');
  return next is((select string_agg(x2 ->> 'branch_name_ar', ',') from jsonb_array_elements(e -> 'rows') x2), (select name_ar from public.branches where id = tests.tr_k(r, 'b')), 'the list shows only the vouchers of his branch');
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  return next is((select count(*)::int from public.stock_vouchers), 1, 'RLS: the table too');
  -- cross-company ids in the payload
  v_ob := tests.stk_batch(tests.tr_k(o, 'company'), v_ot, 'OB', null);
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', o ->> 'w', 'reason_id', tests.tr_k(r, 'ri_loss'), 'lines', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'another company''s warehouse is not found ...');
  return next is(e -> 'detail' -> 'errors', '[{"field":"warehouse_id","code":"not_found"}]'::jsonb, '... warehouse_id/not_found');
  e := tests.sv_serr(r, 'km_u', jsonb_build_object('direction', 'issue', 'warehouse_id', tests.tr_k(r, 'w'), 'reason_id', o ->> 'ri_loss', 'lines', jsonb_build_array(tests.sv_l(a, p, 1))));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason_id","code":"not_found"}]'::jsonb, 'another company''s reason: reason_id/not_found');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(oa, p, 1), tests.sv_l(tests.tr_k(r, 't'), p, 1, jsonb_build_object('batch_id', v_ob)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"item_id","code":"not_found"},{"line":2,"field":"batch_id","code":"not_found"}]'::jsonb, 'another company''s item: item_id/not_found; another company''s batch on my item: batch_id/not_found');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(tests.tr_k(r, 't'), p, 1, jsonb_build_object('batch_id', v_ob)))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"batch_id","code":"not_found"}]'::jsonb, 'another company''s batch on my item: batch_id/not_found');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, tests.tr_k(o, 'carton'), 1))));
  return next is(e -> 'detail' -> 'errors', '[{"line":1,"field":"unit_id","code":"not_found"}]'::jsonb, 'another company''s unit: unit_id/not_found');
  perform tests.as_user(tests.tr_k(o, 'user'));
  e := tests.inv_err(format('select public.stock_voucher_post(%L, %L)', tests.tr_k(o, 'company'), x));
  return next is(e ->> 'code', 'NOT_FOUND', 'my voucher id through another company: NOT_FOUND (post)');
  e := tests.inv_err(format('select public.stock_voucher_get(%L, %L)', tests.tr_k(o, 'company'), x));
  return next is(e ->> 'code', 'NOT_FOUND', '... (get)');
  e := tests.inv_err(format('select public.stock_voucher_cancel(%L, %L)', tests.tr_k(o, 'company'), x));
  return next is(e ->> 'code', 'NOT_FOUND', '... (cancel)');
  e := tests.inv_err(format('select public.stock_voucher_post(%L, %L)', c, x));
  return next is(e ->> 'code', 'NOT_A_MEMBER', 'a stranger to the company: NOT_A_MEMBER');
  perform tests.as_user(tests.tr_k(o, 'user'));
  return next is((select count(*)::int from public.stock_vouchers where company_id = c), 0, 'RLS: another company reads none of the vouchers');
  perform tests.as_anon();
  e := tests.inv_err(format('select public.stock_voucher_post(%L, %L)', c, x));
  return next ok(e::text like '%permission denied%', 'anon cannot execute it');
end $$;

-- ------------------------------------------------------------------ 12 idempotency: double post, request ids
create or replace function tests.test_sv_12_idempotency()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv12@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece');
  x uuid; y uuid; e jsonb; res jsonb; res2 jsonb; v_q uuid := gen_random_uuid(); v_q2 uuid := gen_random_uuid(); v_w text; d jsonb; d2 jsonb;
begin
  perform tests.tr_stock_a(r);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2.5))));
  res := tests.sv_post(r, 'km_u', x);
  v_w := tests.tr_written(c);
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'a second post of the same draft: DOCUMENT_NOT_DRAFT');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  return next is(tests.tr_bal(c, w, a), 10::numeric, 'the stock moved once');
  return next is(tests.sv_money(c, x) ->> 'moves', '1', 'one move, one entry');
  -- request ids
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  res := tests.sv_post(r, 'km_u', y, v_q);
  v_w := tests.tr_written(c);
  res2 := tests.sv_post(r, 'km_u', y, v_q);
  return next is(res2 ->> 'replayed', 'true', 'the same request id again: the stored document, replayed: true');
  return next is(res2 -> 'warnings', 'null'::jsonb, '... warnings null (not stored)');
  return next is(res2 ->> 'entry_id', res ->> 'entry_id', '... the same entry');
  return next is(tests.tr_written(c), v_w, '... nothing written');
  e := tests.sv_perr(r, 'mgr_u', y, v_q);
  return next is(e, jsonb_build_object('code', 'DUPLICATE', 'detail', jsonb_build_object('field', 'request_id')), 'another user with that request id: DUPLICATE');
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  e := tests.sv_perr(r, 'km_u', x, v_q);
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, 'that request id on another document: request_id/conflict');
  -- the creation replays too
  d := tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('request_id', v_q2)));
  d2 := tests.sv_save(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('request_id', v_q2)));
  return next is(d2 ->> 'id', d ->> 'id', 'save_draft: the same request id and payload returns the same draft');
  return next is(d2 ->> 'replayed', 'true', '... replayed');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 7)), jsonb_build_object('request_id', v_q2)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"request_id","code":"conflict"}]'::jsonb, '... another payload: request_id/conflict');
  e := tests.sv_serr(r, 'mgr_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1)), jsonb_build_object('request_id', v_q2)));
  return next is(e ->> 'code', 'DUPLICATE', '... another user: DUPLICATE');
  perform tests.as_postgres();
  return next is((select count(*)::int from public.stock_vouchers where company_id = c and client_request_id = v_q2), 1, 'one draft for the request id');
end $$;

-- ------------------------------------------------------------------ 13 cancel
create or replace function tests.test_sv_13_cancel()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv13@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); p uuid := tests.tr_k(r, 'piece'); x uuid; y uuid; e jsonb; v_w text;
begin
  perform tests.tr_stock_a(r);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2))));
  v_w := tests.tr_written(c);
  e := tests.sv_cancel(r, 'km_u', x);
  return next is(e, null::jsonb, 'a storekeeper cancels a draft');
  return next is(tests.sv_status(x), 'cancelled', '... status cancelled');
  perform tests.as_postgres();
  return next is((select cancel_reason || ':' || (cancelled_by is not null)::text from public.stock_vouchers where id = x), 'سبب:true', '... with the reason and who');
  return next is((select count(*)::int from public.stock_moves where company_id = c and source_type = 'stock_voucher'), 0, '... no move');
  return next is(tests.sv_entry(c, x), null::uuid, '... no entry');
  e := tests.sv_perr(r, 'km_u', x);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'cancelled')), 'a cancelled voucher cannot be posted');
  e := tests.sv_cancel(r, 'km_u', x);
  return next is(e ->> 'code', 'DOCUMENT_NOT_DRAFT', '... nor cancelled again');
  e := tests.sv_serr(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2)), jsonb_build_object('id', x)));
  return next is(e -> 'detail' ->> 'status', 'cancelled', '... nor edited');
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2))));
  perform tests.sv_post(r, 'km_u', y);
  e := tests.sv_cancel(r, 'km_u', y);
  return next is(e, jsonb_build_object('code', 'DOCUMENT_NOT_DRAFT', 'detail', jsonb_build_object('status', 'posted')), 'a posted voucher cannot be cancelled');
  e := tests.sv_rerr(r, 'km_u', format('select public.stock_voucher_cancel(%L, %L, %L)', c, x, repeat('x', 401)));
  return next is(e -> 'detail' -> 'errors', '[{"field":"reason","code":"invalid"}]'::jsonb, 'a cancel reason over 400 characters');
end $$;

-- ------------------------------------------------------------------ 14 the reads and cost confidentiality
create or replace function tests.test_sv_14_reads()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv14@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton');
  x uuid; y uuid; z uuid; l jsonb; g jsonb; e jsonb; v_e uuid;
begin
  perform tests.tr_stock_a(r);
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2.5)), '{"note":"أول"}'::jsonb));
  perform tests.sv_post(r, 'km_u', x);
  y := tests.sv_draft(r, 'acc_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(bi, k, 1, '{"unit_cost":24}'::jsonb))));
  perform tests.sv_post(r, 'acc_u', y);
  z := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_gift', jsonb_build_array(tests.sv_l(a, p, 1))));
  -- the list: filters
  l := tests.sv_list(r, 'acc_u');
  return next is(jsonb_array_length(l -> 'rows'), 3, 'the accountant lists the three vouchers');
  return next ok(l -> 'rows' @> jsonb_build_array(jsonb_build_object('id', z)), '... the draft among them');
  return next is((select string_agg(x2 ->> 'status', ',' order by x2 ->> 'status' collate "C") from jsonb_array_elements(l -> 'rows') x2), 'draft,posted,posted', '... with statuses');
  return next is((select (x2 -> 'total_cost') #>> '{}' from jsonb_array_elements(l -> 'rows') x2 where x2 ->> 'id' = x::text), '39.42', 'the accountant sees the total cost of a posted issue');
  return next ok(not (select bool_or(x2 ? 'total_cost') from jsonb_array_elements(l -> 'rows') x2 where x2 ->> 'id' = z::text), '... and none for a draft');
  return next is((tests.sv_list(r, 'acc_u', '{"direction":"receipt"}'::jsonb) -> 'rows' -> 0 ->> 'id'), y::text, 'filter direction');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', '{"status":["draft","cancelled"]}'::jsonb) -> 'rows'), 1, 'filter status (an array)');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', '{"status":"posted"}'::jsonb) -> 'rows'), 2, 'filter status (one)');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', jsonb_build_object('item_id', bi)) -> 'rows'), 1, 'filter item_id');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', jsonb_build_object('reason_id', tests.tr_k(r, 'ri_gift'))) -> 'rows'), 1, 'filter reason_id');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', jsonb_build_object('warehouse_id', tests.tr_k(r, 'w2'))) -> 'rows'), 0, 'filter warehouse_id');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', jsonb_build_object('from', tests.jv_today(), 'to', tests.jv_today())) -> 'rows'), 3, 'filter from / to (today)');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', jsonb_build_object('from', tests.jv_today() + 1)) -> 'rows'), 0, '... tomorrow onwards: none');
  return next is(jsonb_array_length(tests.sv_list(r, 'acc_u', jsonb_build_object('q', (select right(number, 6) from public.stock_vouchers where id = x))) -> 'rows'), 2, 'filter q (part of the number; the same sequence number in ISS and ADD)');
  l := tests.sv_list(r, 'acc_u', '{"limit":2}'::jsonb);
  return next is(jsonb_array_length(l -> 'rows') || ':' || (l ->> 'has_more'), '2:true', 'limit 2: two rows and has_more');
  l := tests.sv_list(r, 'acc_u', '{"limit":2,"offset":2}'::jsonb);
  return next is(jsonb_array_length(l -> 'rows') || ':' || (l ->> 'has_more'), '1:false', 'offset 2: the last row, no more');
  e := tests.sv_rerr(r, 'acc_u', format('select public.stock_voucher_list(%L, %L::jsonb)', c, '{"direction":"x","status":["a"],"warehouse_id":"zz","from":"2026-02-30","limit":0,"offset":-1,"q":5}'));
  return next is(e -> 'detail' -> 'errors', '[{"field":"direction","code":"invalid"},{"field":"status","code":"invalid"},{"field":"warehouse_id","code":"invalid"},{"field":"from","code":"invalid"},{"field":"q","code":"invalid"},{"field":"limit","code":"invalid"},{"field":"offset","code":"invalid"}]'::jsonb,
                 'invalid filters: one error each');
  -- the storekeeper: the same rows, no cost anywhere
  l := tests.sv_list(r, 'km_u');
  return next is(jsonb_array_length(l -> 'rows'), 3, 'the storekeeper lists them too');
  return next is(tests.ad_has_amount(l, array[39.42, 24, 15.77]), false, '... with no cost figure');
  return next is((select bool_or(x2 ? 'total_cost') from jsonb_array_elements(l -> 'rows') x2), false, '... no total_cost key');
  return next is(l ->> 'cost_visible', 'false', '... cost_visible false');
  g := tests.sv_get(r, 'km_u', y);
  return next is(tests.ad_has_amount(g, array[24, 2]), false, 'get: no cost figure for the storekeeper (explicit cost 24, average 2)');
  return next ok(not (g ? 'total_cost') and not (g -> 'lines' -> 0 ? 'unit_cost') and not (g -> 'lines' -> 0 ? 'cost_amount'), '... no cost key');
  return next is(g -> 'lines' -> 0 ->> 'cost_known', 'true', '... only the flag that the item has a known cost');
  g := tests.sv_get(r, 'acc_u', y);
  return next is(g -> 'lines' -> 0 ->> 'unit_cost', '24', 'the accountant''s get: unit_cost per entered unit');
  return next is(g -> 'lines' -> 0 ->> 'cost_amount', '24.00', '... cost_amount');
  return next is(g -> 'lines' -> 0 ->> 'item_code', 'B1', 'the lines carry the item code, name and unit name for the print');
  return next is(g -> 'voucher' ->> 'warehouse_code', 'MAIN', '... the warehouse');
  return next is(g -> 'voucher' ->> 'reason_name_ar', 'فائض وتسوية', '... the reason');
  return next is(g -> 'voucher' ->> 'entry_id', tests.sv_entry(c, y)::text, '... and the entry of a posted voucher');
  e := tests.sv_rerr(r, 'cash_u', format('select public.stock_voucher_list(%L)', c));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', 'a cashier cannot list');
  e := tests.sv_rerr(r, 'cash_u', format('select public.stock_voucher_get(%L, %L)', c, y));
  return next is(e ->> 'code', 'INSUFFICIENT_PERMISSION', '... nor get');
  e := tests.sv_rerr(r, 'user', format('select public.stock_voucher_get(%L, %L)', c, gen_random_uuid()));
  return next is(e ->> 'code', 'NOT_FOUND', 'an unknown voucher: NOT_FOUND');
  -- the tables: the cost table is for inventory.cost.view only; the entry is restricted like the write-off entry
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.stock_voucher_line_costs), 0, 'RLS: the storekeeper reads no cost row');
  return next is((select count(*)::int from public.stock_voucher_lines), 3, '... but the quantity lines');
  v_e := tests.sv_entry(c, x);
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is((select count(*)::int from public.journal_entries where id = v_e), 0, 'the voucher''s entry is restricted: the storekeeper cannot read it (Task CC)');
  return next is((select count(*)::int from public.journal_lines where entry_id = v_e), 0, '... nor its lines');
  perform tests.as_user(tests.tr_k(r, 'acc_u'));
  return next is((select count(*)::int from public.stock_voucher_line_costs), 2, 'the accountant reads the cost rows (the two posted vouchers)');
  return next is((select count(*)::int from public.journal_entries where id = v_e), 1, '... and the entry');
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  return next is((select count(*)::int from public.stock_vouchers), 3, 'a branch manager (inventory.cost.view) reads the vouchers');
end $$;

-- ------------------------------------------------------------------ 15 a draft voucher holds its item and unit like any open document
create or replace function tests.test_sv_15_open_documents()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv15@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); bi uuid := tests.tr_k(r, 'bi'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton');
  x uuid; e jsonb; v_num text; v_new uuid;
begin
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 1))));
  select number into v_num from public.stock_vouchers where id = x;
  -- item_upsert: track_batches off -> on is refused while the draft holds the item (no moves: the open-documents guard speaks)
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.item_upsert(%L, %L::jsonb)', c, tests.inv_item('A1', p, jsonb_build_object('id', a, 'track_batches', true))));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'track_batches', 'reason', 'open_documents', 'documents', jsonb_build_array(v_num))),
                 'item_upsert: a draft voucher is an open document that holds the item (IN_USE open_documents names it)');
  perform tests.sv_cancel(r, 'km_u', x);
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.item_upsert(%L, %L::jsonb)', c, tests.inv_item('A1', p, jsonb_build_object('id', a, 'track_batches', true))));
  return next is(e, null::jsonb, '... a cancelled voucher no longer holds it');
  -- unit_upsert: fractions off are refused while a draft holds a fraction of the unit
  perform tests.as_postgres();
  update public.units set allows_fractions = true where id = k;
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(bi, k, 0.5))));
  select number into v_num from public.stock_vouchers where id = x;
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.unit_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', k, 'name_ar', 'كرتونة', 'allows_fractions', false)));
  return next is(e -> 'detail' ->> 'reason', 'fractions_in_use', 'unit_upsert: a fractional quantity of the unit in a draft voucher blocks turning fractions off');
  return next is(e -> 'detail' -> 'documents', jsonb_build_array(v_num), '... naming the voucher');
  perform tests.sv_cancel(r, 'km_u', x);
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format('select public.unit_upsert(%L, %L::jsonb)', c, jsonb_build_object('id', k, 'name_ar', 'كرتونة', 'allows_fractions', false)));
  return next is(e, null::jsonb, '... a cancelled one does not');
end $$;

-- ------------------------------------------------------------------ 16 the engine and the reports know the new move types
create or replace function tests.test_sv_16_engine_and_reports()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.sv_new('sv16@x.test'); c uuid := tests.tr_k(r, 'company'); a uuid := tests.tr_k(r, 'a'); w uuid := tests.tr_k(r, 'w'); p uuid := tests.tr_k(r, 'piece'); main uuid := tests.tr_k(r, 'main');
  x uuid; y uuid; e jsonb; v jsonb;
begin
  perform tests.tr_stock_a(r);
  -- the engine: the two types, in the right directions, never for transit
  perform tests.as_postgres();
  return next is(tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, 1, null, 'manual_issue', 'stock_voucher', gen_random_uuid(), null, now())$q$, c, main, w, a)) -> 'detail' -> 'errors',
                 '[{"field":"base_qty","code":"wrong_direction"}]'::jsonb, 'manual_issue with a positive quantity is refused: wrong_direction');
  return next is(tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -1, null, 'manual_receipt', 'stock_voucher', gen_random_uuid(), null, now())$q$, c, main, w, a)) -> 'detail' -> 'errors',
                 '[{"field":"base_qty","code":"wrong_direction"}]'::jsonb, 'manual_receipt with a negative quantity is refused: wrong_direction');
  return next is(tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -1, null, 'manual_issue', 'stock_voucher', gen_random_uuid(), null, now())$q$, c, main, tests.tr_k(r, 'transit'), a)) -> 'detail' -> 'errors',
                 '[{"field":"move_type","code":"transit"}]'::jsonb, 'the transit warehouse takes neither type');
  return next is(tests.inv_err(format($q$select private.apply_stock_move(%L, %L, %L, %L, null, -1, null, 'manual_issue', 'stock_voucher', gen_random_uuid(), null, now(), 5)$q$, c, main, w, a)) -> 'detail' -> 'errors',
                 '[{"field":"cost_amount","code":"not_inbound"}]'::jsonb, 'an issue refuses an exact cost amount (only opening_reversal takes one)');
  return next throws_ok(format($q$insert into public.stock_moves (company_id, branch_id, warehouse_id, item_id, move_date, qty, move_type, source_type, source_id)
                                  values (%L, %L, %L, %L, now(), 1, 'manual_bogus', 'x', gen_random_uuid())$q$, c, main, w, a), '23514', null, 'the check constraint knows the two types and no others');
  -- reports
  x := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'issue', 'w', 'ri_loss', jsonb_build_array(tests.sv_l(a, p, 2.5))));
  perform tests.sv_post(r, 'km_u', x);
  y := tests.sv_draft(r, 'km_u', tests.sv_pl(r, 'receipt', 'w', 'rr_adj', jsonb_build_array(tests.sv_l(a, p, 2))));
  perform tests.sv_post(r, 'km_u', y);
  v := tests.ir_call(tests.tr_k(r, 'user'), c, 'report_item_card', jsonb_build_object('item_id', a, 'from', tests.jv_today() - 1));
  return next is((select string_agg(m ->> 'move_type' || ':' || trim_scale((m ->> 'qty')::numeric)::text || ':' || (m ->> 'source_type'), ',' order by (m ->> 'qty')::numeric) from jsonb_array_elements(v -> 'rows') m where m ->> 'source_type' = 'stock_voucher'),
                 'manual_issue:-2.5:stock_voucher,manual_receipt:2:stock_voucher', 'the item card lists the two voucher moves with their types and source');
  return next is((v -> 'totals' ->> 'closing')::numeric, 12::numeric, '... and the closing quantity is 12.5 - 2.5 + 2');
  v := tests.ir_call(tests.tr_k(r, 'user'), c, 'report_stock_valuation');
  return next is((v -> 'totals' ->> 'value')::numeric, tests.stk_ledger(c), 'the valuation report = the inventory account after an issue and a receipt');
  return query select * from tests.stk_ties(c, 'voucher moves: ');
  v := tests.ir_call(tests.tr_k(r, 'user'), c, 'report_slow_moving', '{}'::jsonb);
  return next ok(v is not null, 'the slow-moving report runs (it counts sales only: a voucher is not a sale)');
  v := tests.ir_call(tests.tr_k(r, 'user'), c, 'report_write_offs', '{}'::jsonb);
  return next is(jsonb_array_length(v -> 'rows'), 0, 'the write-off report does not list voucher issues');
end $$;
