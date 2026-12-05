-- T003 Task 9c, migration 20261218000012_inv_ui_reads.sql:
--  * O21 stock_transfer_destinations: the company's active normal warehouses (names only) for the destination of a transfer;
--  * O22 units.allows_fractions: a quantity in a unit that does not allow fractions is a whole number (weighed items: up to 3 decimals in
--    their base unit), on every path that takes a quantity in a unit (opening stock, transfer save and receive, count record, write-off
--    save); unit_upsert writes the flag and refuses turning it off while fractions of the unit are open (documents) or on hand (balances);
--  * my_effective_permissions: the caller's own effective permissions (role + company overrides) and branch scope.
-- Uses tests.tr_* (transfers.test.sql), tests.cn_* (counts.test.sql), tests.ad_* (adjustments.test.sql), tests.os_* (opening_stock.test.sql),
-- tests.inv_* (catalog.test.sql), tests.stk_* (stock_engine.test.sql). The fixtures of those files set the piece unit to allow fractions
-- (their numbers are fractional on purpose) and the carton too; every test here sets the flag it needs explicitly. plpgsql helpers: the file loads before the
-- migration exists (RED run).

-- ------------------------------------------------------------------ helpers (not test_-prefixed)
-- set a unit's flag as postgres (keeps the caller's role and claims)
create or replace function tests.ur_frac(p_unit uuid, p_on boolean)
returns void language plpgsql as $$
declare v_role text := current_setting('role'); v_claims text := current_setting('request.jwt.claims', true);
begin
  reset role;
  execute 'update public.units set allows_fractions = $1 where id = $2' using p_on, p_unit;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  if v_role is not null and v_role <> 'none' then perform set_config('role', v_role, true); end if;
end $$;

-- the {line|row, field, code} entries of a validation error that carry code fraction_not_allowed
create or replace function tests.ur_frac_errs(p_err jsonb)
returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(e order by coalesce((e ->> 'line')::int, (e ->> 'row')::int)), '[]'::jsonb)
    from jsonb_array_elements(coalesce(p_err -> 'detail' -> 'errors', '[]'::jsonb)) e where e ->> 'code' = 'fraction_not_allowed' $$;

-- a transfer company with the piece unit NOT allowing fractions and a kg item K1 (base kg, allows fractions) and a weighed item WG1 (base piece)
create or replace function tests.ur_new(p_email text)
returns jsonb language plpgsql as $$
declare
  r jsonb := tests.tr_new(p_email);
  c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user'); p uuid := tests.tr_k(r, 'piece'); v_kg uuid; v_k uuid; v_wg uuid;
begin
  perform tests.as_postgres();
  select id into v_kg from public.units where company_id = c and name_ar = 'كيلو';
  perform tests.ur_frac(p, false);
  perform tests.ur_frac(tests.tr_k(r, 'carton'), false);
  perform tests.set_claims(u);
  v_k := (public.item_upsert(c, tests.inv_item('K1', v_kg)) ->> 'id')::uuid;
  v_wg := (public.item_upsert(c, tests.inv_item('WG1', p, '{"is_weighed":true,"scale_code":"77"}'::jsonb)) ->> 'id')::uuid;
  return r || jsonb_build_object('kg', v_kg, 'k', v_k, 'wg', v_wg);
end $$;

-- ------------------------------------------------------------------ 01 the column and what onboarding creates
create or replace function tests.test_ur_01_column_and_onboarding()
returns setof text language plpgsql as $$
declare r jsonb := tests.acc_new_company('ur1@x.test'); c uuid := (r ->> 'company')::uuid;
begin
  perform tests.as_postgres();
  return next ok((select a.attnotnull from pg_attribute a where a.attrelid = 'public.units'::regclass and a.attname = 'allows_fractions'),
    'units.allows_fractions exists and is not null');
  return next is((select pg_get_expr(d.adbin, d.adrelid) from pg_attrdef d join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
                   where d.adrelid = 'public.units'::regclass and a.attname = 'allows_fractions'), 'false', '... default false');
  return next is((select string_agg(u.name_ar || '=' || u.allows_fractions::text, ',' order by u.name_ar collate "C")
                    from public.units u where u.company_id = c and u.name_ar in ('حبة', 'كرتونة', 'كيلو', 'جرام', 'لتر')),
    'جرام=true,حبة=false,كرتونة=false,كيلو=true,لتر=true',
    'a new company: kilo, gram and litre allow fractions, piece and carton do not');
end $$;

-- ------------------------------------------------------------------ 02 transfer save
create or replace function tests.test_ur_02_transfer_save()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur2@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); e jsonb;
begin
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(tests.tr_k(r, 'a'), p, 2), tests.tr_line(tests.tr_k(r, 'k'), tests.tr_k(r, 'kg'), 2.75),
         tests.tr_line(tests.tr_k(r, 'bi'), tests.tr_k(r, 'carton'), 1.5), tests.tr_line(tests.tr_k(r, 'ci'), p, 0.5)))));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'a half piece and a half carton are refused');
  return next is(tests.ur_frac_errs(e), '[{"line":3,"field":"qty","code":"fraction_not_allowed"},{"line":4,"field":"qty","code":"fraction_not_allowed"}]'::jsonb,
    '... at their lines (qty / fraction_not_allowed); a whole piece and 2.75 kg pass');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(tests.tr_k(r, 'wg'), p, 1.234)))));
  return next is(e, null, 'a weighed item takes 3 decimals in its base unit, although that unit does not allow fractions');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(tests.tr_k(r, 'wg'), p, 1.2345)))));
  return next is(tests.ur_frac_errs(e), '[{"line":1,"field":"qty","code":"fraction_not_allowed"}]'::jsonb, '... but not 4');
  perform tests.ur_frac(p, true);
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(tests.tr_k(r, 'ci'), p, 0.5)))));
  return next is(e, null, 'once the unit allows fractions, half a piece is saved');
end $$;

-- ------------------------------------------------------------------ 03 transfer receive
create or replace function tests.test_ur_03_transfer_receive()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur3@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); t uuid; e jsonb;
begin
  perform tests.tr_stock_a(r);
  t := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'a'), p, 3)));
  perform public.stock_transfer_send(c, t);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, t, jsonb_build_array(tests.tr_rl(t, 1, 2.5, 'كسر'))));
  return next is(tests.ur_frac_errs(e), '[{"line":1,"field":"qty_received","code":"fraction_not_allowed"}]'::jsonb,
    'receiving 2.5 pieces is refused at the line (qty_received / fraction_not_allowed)');
  return next is(tests.tr_status(t), 'sent', '... and nothing is received');
end $$;

-- ------------------------------------------------------------------ 04 count record (the count is in the base unit)
create or replace function tests.test_ur_04_count_record()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur4@x.test'); k uuid; e jsonb; v jsonb;
begin
  perform tests.tr_stock_a(r);
  k := tests.cn_start(r, 'user');
  perform tests.as_user(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.stock_count_record(%L, %L, %L::jsonb)$q$, tests.tr_k(r, 'company'), k,
         jsonb_build_array(tests.cn_l(tests.tr_k(r, 'ci'), 4), tests.cn_l(tests.tr_k(r, 'a'), 12.5), tests.cn_l(tests.tr_k(r, 'k'), 0.125))));
  return next is(tests.ur_frac_errs(e), '[{"line":2,"field":"counted_qty","code":"fraction_not_allowed"}]'::jsonb,
    '12.5 pieces counted are refused at line 2 (counted_qty); 4 pieces and 0.125 kg pass the rule');
  v := tests.cn_rec(r, 'user', k, jsonb_build_array(tests.cn_l(tests.tr_k(r, 'a'), 12), tests.cn_l(tests.tr_k(r, 'wg'), 0.75)));
  return next ok(v ? 'lines_counted', 'whole pieces and a weighed item''s 0.75 are recorded');
end $$;

-- ------------------------------------------------------------------ 05 write-off save
create or replace function tests.test_ur_05_write_off_save()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur5@x.test'); p uuid := tests.tr_k(r, 'piece'); e jsonb;
begin
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'k'), tests.tr_k(r, 'kg'), 0.5),
         tests.ad_l(tests.tr_k(r, 'a'), p, 1.5))));
  return next is(tests.ur_frac_errs(e), '[{"line":2,"field":"qty","code":"fraction_not_allowed"}]'::jsonb, 'a write-off of 1.5 pieces is refused at line 2');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'a'), p, 2))));
  return next is(e, null, '... 2 pieces are saved');
end $$;

-- ------------------------------------------------------------------ 06 opening stock (validate and apply share the row checks)
create or replace function tests.test_ur_06_opening_stock()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.os_new('ur6@x.test'); c uuid := (r ->> 'company')::uuid; wc text := r ->> 'whcode'; v jsonb; e jsonb;
begin
  perform tests.ur_frac((r ->> 'piece')::uuid, false);
  perform tests.ur_frac((r ->> 'carton')::uuid, false);
  perform tests.set_claims((r ->> 'user')::uuid);
  v := public.opening_stock_validate(c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 10, 12.345), tests.os_row(wc, 'B1', 'كرتونة', 2.5, 30.55),
         tests.os_row(wc, 'T1', 'حبة', 7.25, 3.3333, jsonb_build_object('batch_no', 'L-7'))));
  return next is(v -> 'valid', 'false'::jsonb, 'validate: rows with 2.5 cartons and 7.25 pieces are not valid');
  return next is((select jsonb_agg(x order by (x ->> 'row')::int) from jsonb_array_elements(v -> 'errors') x where x ->> 'code' = 'fraction_not_allowed'),
    '[{"row":2,"field":"qty","code":"fraction_not_allowed"},{"row":3,"field":"qty","code":"fraction_not_allowed"}]'::jsonb, '... at rows 2 and 3 (qty)');
  e := tests.inv_err(format($q$select public.opening_stock_apply(%L, %L::jsonb)$q$, c, jsonb_build_array(tests.os_row(wc, 'A1', 'حبة', 0.5, 1))));
  return next is(e ->> 'code', 'VALIDATION_FAILED', 'apply refuses half a piece too');
end $$;

-- ------------------------------------------------------------------ 07 unit_upsert: the flag, and turning it off while fractions are open
create or replace function tests.test_ur_07_unit_upsert()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur7@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); v jsonb; e jsonb; v_m uuid; t uuid;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v := public.unit_upsert(c, '{"name_ar":"متر","allows_fractions":true}'::jsonb);
  return next is(v -> 'allows_fractions', 'true'::jsonb, 'a new unit can allow fractions (returned)');
  v_m := (v ->> 'id')::uuid;
  v := public.unit_upsert(c, '{"name_ar":"علبة"}'::jsonb);
  return next is(v -> 'allows_fractions', 'false'::jsonb, '... and does not by default');
  return next is(tests.inv_verrs(format($q$select public.unit_upsert(%L, '{"id":"%s","allows_fractions":"yes"}'::jsonb)$q$, c, v_m)),
    '[{"field":"allows_fractions","code":"invalid"}]'::jsonb, 'a non-boolean flag is invalid');
  v := public.unit_upsert(c, jsonb_build_object('id', v_m, 'name_ar', 'متر طولي'));
  return next is(v -> 'allows_fractions', 'true'::jsonb, 'an update without the key keeps the flag');
  -- fractions of the piece in an open draft and on hand
  perform tests.ur_frac(p, true);
  perform tests.tr_stock(r, 'w', 'ci', 2.5, 4);
  t := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'a'), p, 1.5)));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"id":"%s","allows_fractions":false}'::jsonb)$q$, c, p));
  return next is(e ->> 'code', 'IN_USE', 'turning fractions off while they are open is refused (IN_USE)');
  return next is(e -> 'detail' ->> 'field', 'allows_fractions', '... on the field allows_fractions');
  return next is(e -> 'detail' ->> 'reason', 'fractions_in_use', '... reason fractions_in_use');
  return next is(e -> 'detail' -> 'documents', jsonb_build_array((select number from public.stock_transfers where id = t)), '... naming the open draft');
  return next is(e -> 'detail' -> 'balances', '1'::jsonb, '... and the one item with a fractional balance');
  perform public.stock_transfer_cancel(c, t);
  perform tests.tr_stock(r, 'w', 'ci', 0.5, 4);
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v := public.unit_upsert(c, jsonb_build_object('id', p, 'allows_fractions', false));
  return next is(v -> 'allows_fractions', 'false'::jsonb, 'once the draft is cancelled and the balance is whole, it is turned off');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(tests.inv_err(format($q$select public.unit_upsert(%L, '{"id":"%s","allows_fractions":true}'::jsonb)$q$, c, p)) ->> 'code',
    'INSUFFICIENT_PERMISSION', 'a storekeeper cannot change it (inventory.items.manage)');
end $$;

-- ------------------------------------------------------------------ 08 stock_transfer_destinations (O21)
create or replace function tests.test_ur_08_transfer_destinations()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur8@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; v_x uuid; v_s uuid := tests.create_user('ur8.stranger@x.test'); v_exp text;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v_x := (public.warehouse_upsert(c, jsonb_build_object('branch_id', tests.tr_k(r, 'b'), 'code', 'WX', 'name_ar', 'مخزن موقوف')) ->> 'id')::uuid;
  perform public.warehouse_upsert(c, jsonb_build_object('id', v_x, 'branch_id', tests.tr_k(r, 'b'), 'code', 'WX', 'name_ar', 'مخزن موقوف', 'is_active', false));
  perform tests.as_postgres();
  select string_agg(w.code, ',' order by w.code collate "C") into v_exp from public.warehouses w where w.company_id = c and w.kind = 'normal' and w.is_active;
  -- the storekeeper limited to the main branch sees the warehouse of branch B (RLS does not show it to him)
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v := public.stock_transfer_destinations(c);
  return next is((select string_agg(x ->> 'code', ',' order by x ->> 'code' collate "C") from jsonb_array_elements(v -> 'warehouses') x),
    v_exp,
    'a branch-limited storekeeper gets every active normal warehouse of the company (no transit, no inactive)');
  return next ok(exists (select 1 from jsonb_array_elements(v -> 'warehouses') x where x ->> 'id' = tests.tr_k(r, 'wb')::text and x ->> 'branch_name' = 'فرع ب'),
    '... including WB of branch B with its branch name');
  return next is((select string_agg(k, ',' order by k collate "C") from (select distinct jsonb_object_keys(x) k from jsonb_array_elements(v -> 'warehouses') x) s),
    'branch_id,branch_name,branch_name_en,code,id,name_ar,name_en', '... names only: no balance, cost or member key');
  return next is((select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(v) k), 'warehouses', 'the result is {warehouses}');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.stock_transfer_destinations(%L)$q$, c)) ->> 'code', 'INSUFFICIENT_PERMISSION',
    'a cashier (no inventory.transfer) is refused');
  perform tests.as_user(v_s);
  return next is(tests.inv_err(format($q$select public.stock_transfer_destinations(%L)$q$, c)) ->> 'code', 'NOT_A_MEMBER', 'a stranger is refused');
end $$;

-- ------------------------------------------------------------------ 09 my_effective_permissions
create or replace function tests.test_ur_09_my_effective_permissions()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur9@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb; v_s uuid := tests.create_user('ur9.stranger@x.test');
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  perform public.role_override_set(c, 'branch_manager', 'inventory.items.manage', true);
  perform public.role_override_set(c, 'branch_manager', 'inventory.cost.view', false);
  perform tests.as_user(tests.tr_k(r, 'mgr_u'));
  v := public.my_effective_permissions(c);
  return next is((select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(v) k), 'all_branches,branch_ids,permissions,role',
    'the result is {role, permissions, all_branches, branch_ids}: nothing about other members');
  return next is(v ->> 'role', 'branch_manager', 'the caller''s role');
  return next ok((v -> 'permissions') ? 'inventory.items.manage', 'a granted override is in');
  return next ok(not ((v -> 'permissions') ? 'inventory.cost.view'), 'a revoked default is out');
  return next ok((v -> 'permissions') ? 'inventory.adjust', 'role defaults are in');
  perform tests.as_postgres();
  return next is((select count(*)::int from jsonb_array_elements_text(v -> 'permissions') x
                   where not private.role_grants(c, 'branch_manager', x)), 0, 'every key is one the role holds after overrides');
  return next is(jsonb_array_length(v -> 'permissions'),
    (select count(*)::int from (select permission from public.role_permissions union select permission from public.company_role_overrides where company_id = c) p
      where private.role_grants(c, 'branch_manager', p.permission)), '... and every such key is listed');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v := public.my_effective_permissions(c);
  return next is(v -> 'all_branches', 'false'::jsonb, 'a branch-limited member: all_branches false');
  return next is(v -> 'branch_ids', jsonb_build_array(tests.tr_k(r, 'main')), '... and his one branch');
  perform tests.as_user(v_s);
  return next is(tests.inv_err(format($q$select public.my_effective_permissions(%L)$q$, c)) ->> 'code', 'NOT_A_MEMBER', 'a stranger is refused');
end $$;

-- ------------------------------------------------------------------ 10 the two reads write nothing (I3, R53)
-- PostgREST runs a STABLE function in a READ ONLY transaction, where the rate-limit hook returns before counting: the shell's
-- my_effective_permissions (every page) and the transfer screens' stock_transfer_destinations must not spend the caller's rpc:*
-- budget. Both are STABLE with a statement timeout like their siblings, no user-keyed rule names them (invariant 13 holds), and both
-- answer inside a read-only transaction (anything they wrote would fail there with 25006).
create or replace function tests.test_ur_10_reads_are_read_only()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur10@x.test'); c uuid := tests.tr_k(r, 'company'); v_p jsonb; v_d jsonb; v_err text;
begin
  perform tests.as_postgres();
  return next is((select string_agg(p.proname || '=' || p.provolatile::text, ',' order by p.proname collate "C") from pg_proc p
                   where p.pronamespace = 'public'::regnamespace and p.proname in ('my_effective_permissions', 'stock_transfer_destinations')),
    'my_effective_permissions=s,stock_transfer_destinations=s', 'both reads are STABLE (run read-only, never counted by the rate limit)');
  return next is((select count(*)::int from pg_proc p
                   where p.pronamespace = 'public'::regnamespace and p.proname in ('my_effective_permissions', 'stock_transfer_destinations')
                     and p.proconfig @> array['statement_timeout=15s']), 2, '... each with a statement timeout of 15s');
  return next is((select count(*)::int from private.rate_limit_rules rr
                   where rr.key_type = 'user' and rr.scope <> 'rpc:*'
                     and (('rpc:my_effective_permissions') like replace(replace(replace(rr.scope, '\', '\\'), '_', '\_'), '*', '%')
                       or ('rpc:stock_transfer_destinations') like replace(replace(replace(rr.scope, '\', '\\'), '_', '\_'), '*', '%'))),
    0, '... and no user-keyed rate rule names them');
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  begin
    perform set_config('transaction_read_only', 'on', true);
    v_p := public.my_effective_permissions(c);
    v_d := public.stock_transfer_destinations(c);
    raise exception using errcode = 'P0001', message = 'UR10_ROLLBACK';
  exception when others then
    v_err := sqlerrm;
  end;
  return next is(v_err, 'UR10_ROLLBACK', 'both answered inside a read-only transaction: they write nothing');
  return next ok(v_p ? 'permissions' and v_d ? 'warehouses', '... with their usual answers');
end $$;

-- ------------------------------------------------------------------ 11 R52: a non-integer factor needs a base unit that takes fractions
-- (owner ruling on review I-1 (c)): a whole-only base unit can never hold a fractional balance through a unit factor, so a count in the base
-- unit can always record what is there. The smallest unit is made the base (piece base, carton 24), or the base unit allows fractions.
create or replace function tests.test_ur_11_item_factor_needs_fractional_base()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur11@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton');
  kg uuid := tests.tr_k(r, 'kg'); v_g uuid; v_i uuid;
begin
  perform tests.as_postgres();
  select id into v_g from public.units where company_id = c and name_ar = 'جرام';
  perform tests.set_claims(tests.tr_k(r, 'user'));
  -- carton base (whole), piece factor 1/24
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('F0', k, jsonb_build_object('units', jsonb_build_array(
           jsonb_build_object('unit_id', k, 'factor', 1), jsonb_build_object('unit_id', p, 'factor', 0.041667)))))),
    '[{"field":"units[1].factor","code":"fraction_base"}]'::jsonb,
    'a carton-based item cannot have a piece of factor 0.041667: VALIDATION_FAILED at units[1].factor (fraction_base)');
  -- the other way round is the rule's answer: piece base, carton 24
  v_i := (public.item_upsert(c, tests.inv_item('F1', p, jsonb_build_object('units', jsonb_build_array(
           jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', k, 'factor', 24))))) ->> 'id')::uuid;
  return next ok(v_i is not null, 'piece base with a carton of 24 is saved');
  -- a base unit that takes fractions may have any factor
  return next ok((public.item_upsert(c, tests.inv_item('F2', kg, jsonb_build_object('units', jsonb_build_array(
           jsonb_build_object('unit_id', kg, 'factor', 1), jsonb_build_object('unit_id', v_g, 'factor', 0.001))))) ->> 'id') is not null,
    'a kilo base with a gram of factor 0.001 is saved (kilo allows fractions)');
  -- changing the base into a whole-only unit while a factor is not whole
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', (select id from public.items where company_id = c and code = 'F2'),
           'base_unit_id', p, 'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', kg, 'factor', 0.5))))),
    '[{"field":"units[1].factor","code":"fraction_base"}]'::jsonb,
    'moving an item to a whole-only base while it keeps a factor of 0.5 is refused at that factor');
  return next is((select string_agg(u.name_ar, ',') from public.items i join public.units u on u.id = i.base_unit_id where i.company_id = c and i.code = 'F2'),
    'كيلو', '... and the item keeps its kilo base');
end $$;

-- ------------------------------------------------------------------ 12 R52: unit_upsert refuses turning fractions off on a base with such factors
create or replace function tests.test_ur_12_unit_off_with_fractional_factors()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur12@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); v_b uuid; e jsonb; v jsonb;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v_b := (public.unit_upsert(c, '{"name_ar":"صندوق","allows_fractions":true}'::jsonb) ->> 'id')::uuid;
  perform public.item_upsert(c, tests.inv_item('BX1', v_b, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', v_b, 'factor', 1), jsonb_build_object('unit_id', p, 'factor', 0.25)))));
  perform public.item_upsert(c, tests.inv_item('BX2', v_b));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"id":"%s","allows_fractions":false}'::jsonb)$q$, c, v_b));
  return next is(e ->> 'code', 'IN_USE', 'turning fractions off on the base of an item with a factor of 0.25 is refused');
  return next is(e -> 'detail' ->> 'reason', 'fractional_factors', '... reason fractional_factors');
  return next is(e -> 'detail' -> 'items', '["BX1"]'::jsonb, '... naming that item (not BX2, whose units are whole)');
  perform public.item_upsert(c, jsonb_build_object('id', (select id from public.items where company_id = c and code = 'BX1'),
            'units', jsonb_build_array(jsonb_build_object('unit_id', v_b, 'factor', 1), jsonb_build_object('unit_id', p, 'factor', 4))));
  v := public.unit_upsert(c, jsonb_build_object('id', v_b, 'allows_fractions', false));
  return next is(v -> 'allows_fractions', 'false'::jsonb, 'once the factor is whole, it is turned off');
end $$;

-- ------------------------------------------------------------------ 13 R52: the item import follows the same rule
create or replace function tests.test_ur_13_import_factor_needs_fractional_base()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur13@x.test'); c uuid := tests.tr_k(r, 'company'); v jsonb;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v := public.import_items_validate(c, jsonb_build_array(
         tests.ii_row('IM1', 'كرتونة', '{"units":"حبة:0.5"}'::jsonb),
         tests.ii_row('IM2', 'حبة', '{"units":"كرتونة:24"}'::jsonb),
         tests.ii_row('IM3', 'كيلو', '{"units":"جرام:0.001"}'::jsonb),
         tests.ii_row('IM4', 'علبة جديدة', '{"units":"حبة:0.25"}'::jsonb)));
  return next is((select jsonb_agg(x order by (x ->> 'row')::int) from jsonb_array_elements(v -> 'errors') x),
    '[{"row":1,"field":"units","code":"fraction_base"},{"row":4,"field":"units","code":"fraction_base"}]'::jsonb,
    'rows 1 (carton base, piece 0.5) and 4 (a new base unit is whole-only) are refused at units; piece base and kilo base pass');
end $$;

-- ------------------------------------------------------------------ 14 the weighed-item rule, explicit
-- A weighed item takes at most 3 decimals in its BASE unit, always (the scale's grams), even when that unit allows more; in any other unit
-- the unit's own flag decides.
create or replace function tests.test_ur_14_weighed_rule()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur14@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); kg uuid := tests.tr_k(r, 'kg');
  v_g uuid; v_wk uuid; e jsonb;
begin
  perform tests.as_postgres();
  select id into v_g from public.units where company_id = c and name_ar = 'جرام';
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v_wk := (public.item_upsert(c, tests.inv_item('WK1', kg, jsonb_build_object('is_weighed', true, 'scale_code', '78', 'units', jsonb_build_array(
             jsonb_build_object('unit_id', kg, 'factor', 1), jsonb_build_object('unit_id', v_g, 'factor', 0.001))))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(v_wk, kg, 1.2345)))));
  return next is(tests.ur_frac_errs(e), '[{"line":1,"field":"qty","code":"fraction_not_allowed"}]'::jsonb,
    'a weighed item: 1.2345 kg in its base unit is refused although kilo allows fractions (3 decimals at most)');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(v_wk, kg, 1.234)))));
  return next is(e, null, '... 1.234 kg passes');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(v_wk, v_g, 12.5)))));
  return next is(e, null, '... and 12.5 g in another unit is the unit flag''s decision (gram allows fractions)');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'wg'), p, 0.0005))));
  return next is(tests.ur_frac_errs(e), '[{"line":1,"field":"qty","code":"fraction_not_allowed"}]'::jsonb,
    'a weighed piece-based item: 0.0005 in a write-off is refused (4 decimals)');
end $$;

-- ------------------------------------------------------------------ 15 IN_USE through a count, a write-off draft and a SENT transfer; anon and signed-out callers
create or replace function tests.test_ur_15_in_use_paths_and_callers()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.ur_new('ur15@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); e jsonb; t uuid; k uuid; v_adj jsonb;
begin
  perform tests.ur_frac(p, true);
  perform tests.tr_stock(r, 'w', 'a', 10, 4);
  -- a sent transfer of 1.5 pieces
  t := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'a'), p, 1.5)));
  perform public.stock_transfer_send(c, t);
  -- a write-off draft of 0.5 pieces
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  v_adj := public.stock_adjustment_save_draft(c, tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'a'), p, 0.5))));
  -- a count with 2.5 counted (piece is the base of A)
  k := tests.cn_start(r, 'user');
  perform tests.cn_rec(r, 'user', k, jsonb_build_array(tests.cn_l(tests.tr_k(r, 'ci'), 2.5)));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"id":"%s","allows_fractions":false}'::jsonb)$q$, c, p));
  return next is(e -> 'detail' ->> 'reason', 'fractions_in_use', 'open fractions in a sent transfer, a write-off draft and a count refuse turning the flag off');
  return next is(jsonb_array_length(e -> 'detail' -> 'documents'), 3, '... the three documents are named');
  -- the two reads: anon has no EXECUTE, a signed-out caller is NOT_AUTHENTICATED
  perform tests.as_postgres();
  return next is(has_function_privilege('anon', 'public.my_effective_permissions(uuid)', 'execute')
                 or has_function_privilege('anon', 'public.stock_transfer_destinations(uuid)', 'execute'), false, 'anon cannot execute the two reads');
  perform set_config('request.jwt.claims', '', true);
  perform set_config('role', 'authenticated', true);
  return next is(tests.inv_err(format($q$select public.my_effective_permissions(%L)$q$, c)) ->> 'code', 'NOT_AUTHENTICATED', 'no session: NOT_AUTHENTICATED');
  return next is(tests.inv_err(format($q$select public.stock_transfer_destinations(%L)$q$, c)) ->> 'code', 'NOT_AUTHENTICATED', '... for both');
  perform tests.as_postgres();
end $$;

-- ------------------------------------------------------------------ R54 (controller ruling): a whole-only base unit takes only whole base quantities
-- When an item's base unit does not allow fractions and the line is in another unit, qty x factor must obey the base unit's rule: a whole
-- number, or at most 3 decimals for a weighed item. A base unit that allows fractions adds nothing (12.5 g of a kilo-based item stays fine).
-- the {line|row, field, code, unit, qty, base_unit, base_qty} entries of fraction_base_qty
create or replace function tests.ur_bq_errs(p_err jsonb)
returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(e order by coalesce((e ->> 'line')::int, (e ->> 'row')::int)), '[]'::jsonb)
    from jsonb_array_elements(coalesce(p_err -> 'detail' -> 'errors', p_err -> 'errors', '[]'::jsonb)) e where e ->> 'code' = 'fraction_base_qty' $$;

-- a piece-based item PK with a kilo of factor 1 (kilo allows fractions, piece does not) and a weighed piece-based item WK with a kilo too
create or replace function tests.ur_r54(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.ur_new(p_email); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); kg uuid := tests.tr_k(r, 'kg'); v_pk uuid; v_wk uuid;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v_pk := (public.item_upsert(c, tests.inv_item('PK1', p, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', kg, 'factor', 1))))) ->> 'id')::uuid;
  v_wk := (public.item_upsert(c, tests.inv_item('WK2', p, jsonb_build_object('is_weighed', true, 'scale_code', '79', 'units', jsonb_build_array(
            jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', kg, 'factor', 1))))) ->> 'id')::uuid;
  return r || jsonb_build_object('pk', v_pk, 'wk', v_wk);
end $$;

create or replace function tests.test_ur_16_r54_transfer_save()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_r54('ur16@x.test'); c uuid := tests.tr_k(r, 'company'); kg uuid := tests.tr_k(r, 'kg'); e jsonb; v_g uuid; v_kg2 uuid;
begin
  perform tests.as_postgres();
  select id into v_g from public.units where company_id = c and name_ar = 'جرام';
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v_kg2 := (public.item_upsert(c, tests.inv_item('KG2', kg, jsonb_build_object('units', jsonb_build_array(
             jsonb_build_object('unit_id', kg, 'factor', 1), jsonb_build_object('unit_id', v_g, 'factor', 0.001))))) ->> 'id')::uuid;
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(tests.tr_k(r, 'pk'), kg, 0.5), tests.tr_line(tests.tr_k(r, 'wk'), kg, 0.1255)))));
  return next is(tests.ur_bq_errs(e),
    '[{"line":1,"field":"qty","code":"fraction_base_qty","unit":"كيلو","qty":"0.5","base_unit":"حبة","base_qty":"0.5"},{"line":2,"field":"qty","code":"fraction_base_qty","unit":"كيلو","qty":"0.1255","base_unit":"حبة","base_qty":"0.1255"}]'::jsonb,
    'R54: 0.5 kilo of a piece-based item is half a piece (refused, naming both units and the base quantity); a weighed one takes 3 decimals in its base, not 4');
  return next is(tests.ur_frac_errs(e), '[]'::jsonb, '... and it is not fraction_not_allowed (kilo itself allows fractions)');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(tests.tr_k(r, 'pk'), kg, 2), tests.tr_line(tests.tr_k(r, 'wk'), kg, 0.125)))));
  return next is(e, null, '2 kilo (= 2 pieces) and a weighed 0.125 kilo (= 0.125 piece, 3 decimals) are saved');
  e := tests.inv_err(format($q$select public.stock_transfer_save_draft(%L, %L::jsonb)$q$, c, tests.tr_pl(r, 'w', 'w2', jsonb_build_array(
         tests.tr_line(v_kg2, v_g, 12.5)))));
  return next is(e, null, 'a base unit that allows fractions adds nothing: 12.5 g of a kilo-based item');
end $$;

create or replace function tests.test_ur_17_r54_write_off_and_opening()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_r54('ur17@x.test'); c uuid := tests.tr_k(r, 'company'); kg uuid := tests.tr_k(r, 'kg'); e jsonb; v jsonb; wc text;
begin
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'pk'), kg, 1.5))));
  return next is(tests.ur_bq_errs(e) -> 0 ->> 'code', 'fraction_base_qty', 'a write-off of 1.5 kilo (1.5 pieces) is refused at its line');
  e := tests.ad_derr(r, 'km_u', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(tests.tr_k(r, 'pk'), kg, 3))));
  return next is(e, null, '... 3 kilo are saved');
  perform tests.as_postgres();
  select code into wc from public.warehouses where id = tests.tr_k(r, 'w');
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v := public.opening_stock_validate(c, jsonb_build_array(tests.os_row(wc, 'PK1', 'كيلو', 1.5, 10), tests.os_row(wc, 'PK1', 'كيلو', 4, 10)));
  return next is((select jsonb_agg(x - 'unit' - 'qty' - 'base_unit' - 'base_qty' order by (x ->> 'row')::int) from jsonb_array_elements(v -> 'errors') x where x ->> 'code' = 'fraction_base_qty'),
    '[{"row":1,"field":"qty","code":"fraction_base_qty"}]'::jsonb, 'opening stock: 1.5 kilo of the piece-based item is refused at the row''s qty, 4 kilo pass');
end $$;

create or replace function tests.test_ur_18_r54_receive_and_replay()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_r54('ur18@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); kg uuid := tests.tr_k(r, 'kg'); t uuid; t2 uuid; e jsonb; v jsonb; v_req uuid := gen_random_uuid();
begin
  perform tests.tr_stock(r, 'w', 'pk', 20, 4);
  t := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'pk'), kg, 2)));
  perform public.stock_transfer_send(c, t);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, t, jsonb_build_array(tests.tr_rl(t, 1, 1.5, 'نقص'))));
  return next is(tests.ur_bq_errs(e) -> 0 ->> 'field', 'qty_received', 'receiving 1.5 kilo of a piece-based item (1.5 pieces) is refused at qty_received');
  return next is(tests.tr_status(t), 'sent', '... nothing is received');
  -- the replay branch: a receive accepted with a request_id answers again, without re-reading the lines
  perform tests.ur_frac(p, true);
  t2 := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'pk'), kg, 1.5)));
  perform public.stock_transfer_send(c, t2);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  v := public.stock_transfer_receive(c, t2, jsonb_build_object('request_id', v_req, 'lines', jsonb_build_array(tests.tr_rl(t2, 1, 1.5))));
  return next is(tests.tr_status(t2), 'received', 'with piece allowing fractions, 1.5 kilo is received');
  perform tests.ur_frac(p, false);
  perform tests.as_user(tests.tr_k(r, 'kb_u'));
  e := tests.inv_err(format($q$select public.stock_transfer_receive(%L, %L, %L::jsonb)$q$, c, t2,
         jsonb_build_object('request_id', v_req, 'lines', jsonb_build_array(tests.tr_rl(t2, 1, 1.5)))));
  return next is(e, null, '... and its replay still answers after the flag is off (the replay never re-validates the lines)');
end $$;

create or replace function tests.test_ur_19_r54_unit_off_with_fractional_base_lines()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_r54('ur19@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); kg uuid := tests.tr_k(r, 'kg'); t uuid; e jsonb;
begin
  perform tests.ur_frac(p, true);
  t := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'pk'), kg, 0.5)));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.unit_upsert(%L, '{"id":"%s","allows_fractions":false}'::jsonb)$q$, c, p));
  return next is(e -> 'detail' ->> 'reason', 'fractions_in_use', 'turning the base unit''s fractions off is refused while a draft holds half a piece in kilo');
  return next is(e -> 'detail' -> 'documents', jsonb_build_array((select number from public.stock_transfers where id = t)), '... naming that draft');
end $$;

-- ------------------------------------------------------------------ final fix wave, DB I-1 + M-1: the stock identity of an item with OPEN documents
-- item_upsert refuses changing the base unit, track_batches, is_weighed (true -> false) or the kind (stock -> service) of an item that an open
-- document holds (transfer draft or sent, write-off draft, count in progress or submitted): IN_USE {field, reason:'open_documents', documents}
-- naming the documents (as fractions_in_use does). Stored quantities are in the base unit: a new base would re-scale them (the reviewer's
-- reproductions: 2.5 counted on a kilo base posted as 2.5 pieces; a draft of 2 cartons x 24 = base_qty 48 sent as 48 cartons).
create or replace function tests.ur_doc_no(p_table text, p_id uuid)
returns text language plpgsql as $$
declare v text; v_role text := current_setting('role'); v_claims text := current_setting('request.jwt.claims', true);
begin
  perform tests.as_postgres();
  execute format('select number from public.%I where id = $1', p_table) into v using p_id;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  if v_role is not null and v_role <> 'none' then perform set_config('role', v_role, true); end if;
  return v;
end $$;

-- a kilo-based item KX (piece of factor 1, no moves) and a piece-based item CX with a carton of 24 (no moves)
create or replace function tests.ur_ox(p_email text)
returns jsonb language plpgsql as $$
declare r jsonb := tests.ur_r54(p_email); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); kg uuid := tests.tr_k(r, 'kg');
  k uuid := tests.tr_k(r, 'carton'); v_kx uuid; v_cx uuid;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v_kx := (public.item_upsert(c, tests.inv_item('KX', kg, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', kg, 'factor', 1), jsonb_build_object('unit_id', p, 'factor', 1))))) ->> 'id')::uuid;
  v_cx := (public.item_upsert(c, tests.inv_item('CX', p, jsonb_build_object('units', jsonb_build_array(
            jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', k, 'factor', 24))))) ->> 'id')::uuid;
  return r || jsonb_build_object('kx', v_kx, 'cx', v_cx);
end $$;

create or replace function tests.test_ur_20_base_unit_open_count()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_ox('ur20@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); kg uuid := tests.tr_k(r, 'kg');
  kx uuid := tests.tr_k(r, 'kx'); k uuid; e jsonb;
begin
  -- scenario A: an open count holds 2.5 (kilo) of KX
  k := tests.cn_start(r, 'user');
  perform tests.cn_rec(r, 'user', k, jsonb_build_array(tests.cn_l(kx, 2.5)));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', kx, 'base_unit_id', p,
         'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', kg, 'factor', 1)))));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'base_unit_id', 'reason', 'open_documents',
                   'documents', jsonb_build_array(tests.ur_doc_no('stock_counts', k)))),
    'an open count holding 2.5 kilo: the base cannot become the piece (IN_USE open_documents, naming the count)');
  return next is((select u.name_ar from public.items i join public.units u on u.id = i.base_unit_id where i.id = kx), 'كيلو', '... the item keeps its kilo base');
  -- a submitted count still holds the item
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_count_submit(c, k);
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', kx, 'base_unit_id', p,
         'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', kg, 'factor', 1)))));
  return next is(e -> 'detail' ->> 'reason', 'open_documents', 'a submitted count still holds the item');
  -- the count is cancelled: the base may change (the item has no moves)
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_count_cancel(c, k);
  perform tests.set_claims(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', kx, 'base_unit_id', p,
         'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', kg, 'factor', 1))))), null,
    'once the count is cancelled, the base changes');
end $$;

create or replace function tests.test_ur_21_base_unit_open_transfer_and_write_off()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_ox('ur21@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); k uuid := tests.tr_k(r, 'carton');
  cx uuid := tests.tr_k(r, 'cx'); t uuid; t2 uuid; a uuid; e jsonb; v_cb jsonb;
begin
  v_cb := jsonb_build_object('id', cx, 'base_unit_id', k, 'units', jsonb_build_array(jsonb_build_object('unit_id', k, 'factor', 1)));
  -- scenario B: a transfer draft of 2 cartons x 24 (base_qty 48 pieces)
  t := tests.tr_draft(r, 'user', 'w', 'w2', jsonb_build_array(tests.tr_line(cx, k, 2)));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, v_cb));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'base_unit_id', 'reason', 'open_documents',
                   'documents', jsonb_build_array(tests.ur_doc_no('stock_transfers', t)))),
    'a transfer draft of 2 cartons (48 pieces): the base cannot become the carton (IN_USE open_documents, naming the draft)');
  -- a write-off draft too; both documents are named, sorted
  a := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(cx, p, 3))));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, v_cb));
  return next is(e -> 'detail' -> 'documents',
    (select jsonb_agg(x order by x collate "C") from unnest(array[tests.ur_doc_no('stock_transfers', t), tests.ur_doc_no('stock_adjustments', a)]) x),
    '... with a write-off draft as well: both documents are named');
  -- track_batches and the kind are held the same way
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', cx, 'track_batches', true)));
  return next is(e -> 'detail' ->> 'field', 'track_batches', 'track_batches cannot change while open documents hold the item');
  return next is(e -> 'detail' ->> 'reason', 'open_documents', '... open_documents');
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', cx, 'kind', 'service')));
  return next is(e -> 'detail' ->> 'field', 'kind', 'the kind cannot leave stock while open documents hold the item');
  -- other changes still save (a name, a non-base factor: lines keep their own stored factor and base quantity)
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', cx, 'name_ar', 'اسم جديد',
         'units', jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1), jsonb_build_object('unit_id', k, 'factor', 20))))), null,
    'a new name and a new carton factor save; the open lines keep their stored factor and base quantity');
  return next is((select l.base_qty from public.stock_transfer_lines l where l.transfer_id = t), 48.000000::numeric, '... the draft still moves 48 pieces');
  -- cancelled documents release the item
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_transfer_cancel(c, t);
  perform public.stock_adjustment_cancel(c, a);
  perform tests.set_claims(tests.tr_k(r, 'user'));
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', cx, 'track_batches', true))), null,
    'once both are cancelled, the item is released (track_batches changes; the cancelled lines still reference the piece unit, so dropping it stays IN_USE referenced)');
  -- a SENT transfer (in transit): the item has moves, so has_moves answers first
  perform tests.tr_stock(r, 'w', 'a', 10, 4);
  t2 := tests.tr_draft(r, 'user', 'w', 'wb', jsonb_build_array(tests.tr_line(tests.tr_k(r, 'a'), p, 2)));
  perform public.stock_transfer_send(c, t2);
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', tests.tr_k(r, 'a'), 'base_unit_id', k,
         'units', jsonb_build_array(jsonb_build_object('unit_id', k, 'factor', 1)))));
  return next is(e -> 'detail' ->> 'reason', 'has_moves', 'an item in transit has moves: has_moves');
end $$;

create or replace function tests.test_ur_22_weighed_off_held()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_ox('ur22@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); wk uuid := tests.tr_k(r, 'wk');
  a uuid; e jsonb; v_off jsonb;
begin
  v_off := jsonb_build_object('id', wk, 'is_weighed', false, 'scale_code', null);
  -- M-1: a weighed item on a whole-only base holds 1.234 pieces in a write-off draft; clearing the flag would break the base rule
  a := tests.ad_draft(r, 'user', tests.ad_pl(r, 'w', 'damaged', jsonb_build_array(tests.ad_l(wk, p, 1.234))));
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, v_off));
  return next is(e, jsonb_build_object('code', 'IN_USE', 'detail', jsonb_build_object('field', 'is_weighed', 'reason', 'open_documents',
                   'documents', jsonb_build_array(tests.ur_doc_no('stock_adjustments', a)))),
    'is_weighed cannot be cleared while a write-off draft holds the item (IN_USE open_documents)');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.stock_adjustment_cancel(c, a);
  -- with moves (a weighed balance of 1.234): has_moves
  perform tests.tr_stock(r, 'w', 'wk', 1.234, 10);
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, v_off));
  return next is(e -> 'detail', '{"field":"is_weighed","reason":"has_moves"}'::jsonb, 'is_weighed cannot be cleared once the item has moves (has_moves)');
  -- turning it ON is not held (a weighed item only gains the 3-decimal exemption)
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c,
         jsonb_build_object('id', tests.tr_k(r, 'kx'), 'is_weighed', true, 'scale_code', '81'))), null, 'turning is_weighed on is not held');
end $$;

-- ------------------------------------------------------------------ final fix wave, DB I-4: identifiers a scanner and a person can find
-- One explicit character list (not the database's collation): the invisible characters (C0/C1 controls, no-break and other Unicode spaces,
-- soft hyphen, the Arabic letter mark, bidi marks / embeddings / isolates, zero-width characters, word joiner, variation selectors, BOM,
-- Hangul fillers). A code or name loses them at its ends (private.trim_ws, as the import always did); a code that still holds one inside is
-- refused code/invalid_chars. A barcode is printable ASCII (U+0021-U+007E) only: a scanner never sends Arabic-Indic digits or marks
-- (units[i].barcodes[j]/invalid_chars); blanks and controls inside stay /invalid. The column checks hold the same rules.
create or replace function tests.test_ur_23_item_code_and_barcode_chars()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_new('ur23@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); v jsonb;
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  -- edges: trimmed (NBSP before, RLM after; ZWSP and BOM around)
  v := public.item_upsert(c, tests.inv_item(U&'\00A0X1\200F', p));
  return next is(v ->> 'code', 'X1', 'a code wrapped in NBSP / RLM is stored trimmed (X1): findable, no look-alike duplicate');
  return next is((select code from public.items where id = (v ->> 'id')::uuid), 'X1', '... as stored');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item(U&'\200Bx1\FEFF', p))) -> 'detail',
    '{"field":"code"}'::jsonb, 'ZWSP / BOM around a code that differs only by case: trimmed, then DUPLICATE code');
  -- inside: refused
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item(U&'X\200B2', p))),
    '[{"field":"code","code":"invalid_chars"}]'::jsonb, 'a zero-width space inside a code: code/invalid_chars');
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item(U&'X\00A02', p))),
    '[{"field":"code","code":"invalid_chars"}]'::jsonb, 'a no-break space inside a code: code/invalid_chars');
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item(U&'X\202E2', p))),
    '[{"field":"code","code":"invalid_chars"}]'::jsonb, 'a bidi override inside a code: code/invalid_chars');
  return next ok((public.item_upsert(c, tests.inv_item('A 12', p)) ->> 'id') is not null, 'an ordinary space inside a code stays valid (A 12)');
  return next ok((public.item_upsert(c, tests.inv_item('صنف-٣', p)) ->> 'id') is not null, 'Arabic letters and digits in a CODE stay valid (a code is typed, not scanned)');
  -- the name loses its invisible ends too
  v := public.item_upsert(c, tests.inv_item('NM1', p, jsonb_build_object('name_ar', U&'\200Fسكر\00A0')));
  return next is((select name_ar from public.items where id = (v ->> 'id')::uuid), 'سكر', 'the Arabic name is trimmed of RLM / NBSP');
  -- barcodes
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('BC1', p, jsonb_build_object('units',
           jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', jsonb_build_array('١٢٣٤', U&'12\200B34', 'ABC-12', '۱۲۳'))))))),
    '[{"field":"units[0].barcodes[0]","code":"invalid_chars"},{"field":"units[0].barcodes[1]","code":"invalid_chars"},{"field":"units[0].barcodes[3]","code":"invalid_chars"}]'::jsonb,
    'Arabic-Indic and Persian digits and a zero-width space in a barcode: invalid_chars at each; ASCII letters and a dash stay valid');
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('BC2', p, jsonb_build_object('units',
           jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', jsonb_build_array('12 34', E'12\t34'))))))),
    '[{"field":"units[0].barcodes[0]","code":"invalid"},{"field":"units[0].barcodes[1]","code":"invalid"}]'::jsonb,
    'a blank or a tab inside a barcode stays invalid');
  v := public.item_upsert(c, tests.inv_item('BC3', p, jsonb_build_object('units',
         jsonb_build_array(jsonb_build_object('unit_id', p, 'factor', 1, 'barcodes', jsonb_build_array(U&'\200F6221000123'))))));
  return next is(v -> 'units' -> 0 -> 'barcodes', '["6221000123"]'::jsonb, 'an RLM before a barcode is trimmed: what a scanner sends is found');
end $$;

create or replace function tests.test_ur_24_scale_code_single_error()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_new('ur24@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece');
begin
  perform tests.set_claims(tests.tr_k(r, 'user'));
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('SW1', p, '{"is_weighed":true,"scale_code":"٧٧"}'::jsonb))),
    '[{"field":"scale_code","code":"invalid_chars"}]'::jsonb, 'a weighed item with an Arabic-digit scale code: ONE error, scale_code/invalid_chars (no spurious required)');
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('SW2', p, '{"is_weighed":true,"scale_code":"7x"}'::jsonb))),
    '[{"field":"scale_code","code":"invalid"}]'::jsonb, '... an ASCII scale code that is not digits: ONE error, scale_code/invalid');
  return next is(tests.inv_verrs(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('SW3', p, '{"is_weighed":true}'::jsonb))),
    '[{"field":"scale_code","code":"required"}]'::jsonb, '... no scale code at all: scale_code/required');
  return next is(tests.inv_err(format($q$select public.item_upsert(%L, %L::jsonb)$q$, c, tests.inv_item('SW4', p, jsonb_build_object('is_weighed', true, 'scale_code', U&' 078\200F')))), null,
    '... blanks and marks around a good scale code are trimmed (078 = 78)');
end $$;

create or replace function tests.test_ur_25_identifier_column_checks_and_import()
returns setof text language plpgsql as $$
declare r jsonb := tests.ur_new('ur25@x.test'); c uuid := tests.tr_k(r, 'company'); p uuid := tests.tr_k(r, 'piece'); v_i uuid; v_iu uuid; v jsonb;
begin
  perform tests.as_postgres();
  return next throws_ok(format($q$insert into public.items (company_id, code, name_ar, base_unit_id) values (%L, %L, 'x', %L)$q$, c, U&'Z1\200F', p),
    '23514', null, 'the column check refuses a code holding an invisible character');
  return next throws_ok(format($q$insert into public.items (company_id, code, name_ar, base_unit_id) values (%L, ' Z2', 'x', %L)$q$, c, p),
    '23514', null, '... and a code with a blank at its end');
  insert into public.items (company_id, code, name_ar, base_unit_id) values (c, 'Z3', 'x', p) returning id into v_i;
  insert into public.item_units (company_id, item_id, unit_id, factor) values (c, v_i, p, 1) returning id into v_iu;
  return next throws_ok(format($q$insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode) values (%L, %L, %L, '١٢٣٤')$q$, c, v_i, v_iu),
    '23514', null, 'the column check refuses a barcode in Arabic-Indic digits');
  return next lives_ok(format($q$insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode) values (%L, %L, %L, 'AB-12/x')$q$, c, v_i, v_iu),
    '... and keeps printable ASCII');
  -- the import: the same rules
  perform tests.set_claims(tests.tr_k(r, 'user'));
  v := public.import_items_validate(c, jsonb_build_array(
    tests.ii_row(U&'I\200B1', 'حبة'), tests.ii_row(U&'\00A0I2\200F', 'حبة'), tests.ii_row('I3', 'حبة', jsonb_build_object('barcodes', U&'12\00A034'))));
  return next is(v -> 'errors', '[{"row":1,"field":"code","code":"invalid_chars"},{"row":3,"field":"barcodes","code":"invalid_chars"}]'::jsonb,
    'the import: a zero-width space inside a code is code/invalid_chars (its ends are trimmed: row 2 passes), a no-break space inside a barcode barcodes/invalid_chars');
end $$;
