-- T004 Task 6: pos_bootstrap and pos_delta (migration 20270112000006): the reference data of the terminal branch, no cost,
-- the rate limit, the changed items since a time (a deleted barcode included), the current rate and the resolved issues.
-- Helpers: sync.test.sql (tests.pos_*).

create or replace function tests.pos_boot(r jsonb, p_user text, p_term text)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.pos_bootstrap(tests.tr_k(r, 'company'), tests.tr_k(r, p_term));
end $$;

create or replace function tests.pos_dl(r jsonb, p_user text, p_term text, p_since timestamptz)
returns jsonb language plpgsql as $$
begin
  perform tests.as_user(tests.tr_k(r, p_user));
  return public.pos_delta(tests.tr_k(r, 'company'), tests.tr_k(r, p_term), p_since);
end $$;

-- ------------------------------------------------------------------ 01 bootstrap
create or replace function tests.test_pos_bd_01_bootstrap()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pbd01@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; k int; e jsonb; v_a jsonb;
begin
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next is(o -> 'terminal' ->> 'code', 'MAIN1', 'the terminal');
  return next is(o -> 'branch' ->> 'id', r ->> 'main', 'the terminal branch');
  return next is(o -> 'warehouse' ->> 'id', r ->> 'w', 'the branch sales warehouse');
  return next is((o -> 'rates' ->> 'USD')::numeric, 2650::numeric, 'the current USD rate');
  return next ok(o ? 'server_time' and o ? 'subscription_ends_at', 'server_time and subscription_ends_at');
  v_a := (select x from jsonb_array_elements(o -> 'items') x where x ->> 'id' = r ->> 'a');
  return next ok(v_a is not null and jsonb_array_length(v_a -> 'units') >= 1, 'the items with their units');
  return next ok(jsonb_array_length(o -> 'customers') >= 3, 'the customers (cash, credit, USD)');
  return next is((select x ->> 'balance' from jsonb_array_elements(o -> 'customers') x where x ->> 'id' = r ->> 'cc')::numeric, 0::numeric,
                 '... with their balance');
  return next is((select (x ->> 'qty')::numeric from jsonb_array_elements(o -> 'stock') x where x ->> 'item_id' = r ->> 'a'), 100::numeric,
                 'the stock of the branch warehouse');
  -- E2-C3: the approval PIN hash never reaches a device; the POS PIN hash only for a member who set one
  return next ok(exists (select 1 from jsonb_array_elements(o -> 'users') x where x ->> 'member_id' = r ->> 'mgr_m'
                           and not x ? 'pos_pin_hash' and x -> 'permissions' ? 'sales.discount.approve'),
                 'the branch users with their permissions; no POS PIN set = no hash');
  return next ok(o::text !~ '"pin_hash"' and o::text !~ '\$2[aby]\$', 'no approval PIN hash and no bcrypt hash anywhere in the bootstrap');
  return next ok(not exists (select 1 from jsonb_array_elements(o -> 'users') x where x ->> 'member_id' = r ->> 'km_m'),
                 '... only members who can use the POS');
  return next ok(o::text !~* '"[a-z_]*(cost|margin|profit|stock_value|value_base)[a-z_]*"', 'no cost anywhere in the bootstrap');
  return next ok(o ? 'quick_buttons' and o ? 'taxes' and o ? 'units' and o ? 'price_lists', 'quick buttons, taxes, units, price lists');
  -- the R54 flag of each unit (the device refuses a fraction of a whole-only unit): a whole-only and a fractional unit
  perform tests.as_postgres();
  update public.units set allows_fractions = false where id = tests.tr_k(r, 'carton');
  update public.units set allows_fractions = true where id = tests.tr_k(r, 'piece');
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next is((select (x -> 'allows_fractions')::text from jsonb_array_elements(o -> 'units') x where x ->> 'id' = r ->> 'carton'), 'false',
                 'units carry allows_fractions: false for a whole-only unit');
  return next is((select (x -> 'allows_fractions')::text from jsonb_array_elements(o -> 'units') x where x ->> 'id' = r ->> 'piece'), 'true',
                 '... true for a fractional unit');
  perform tests.as_postgres();
  return next ok((select last_seen_at from public.pos_terminals where id = tests.tr_k(r, 't1')) is not null, 'the terminal is seen');

  perform tests.as_user(tests.tr_k(r, 'km_u'));
  return next is(tests.inv_err(format($q$select public.pos_bootstrap(%L, %L)$q$, c, tests.tr_k(r, 't1'))) ->> 'code', 'INSUFFICIENT_PERMISSION',
                 'pos.use is required');
  perform tests.as_postgres();
  update public.pos_terminals set status = 'pending' where id = tests.tr_k(r, 't2');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.pos_bootstrap(%L, %L)$q$, c, tests.tr_k(r, 't2'))) ->> 'code', 'TERMINAL_NOT_ACTIVE',
                 'a pending terminal: TERMINAL_NOT_ACTIVE');

  for k in 3 .. 6 loop perform tests.pos_boot(r, 'cash_u', 't1'); end loop;   -- two bootstraps above
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.pos_bootstrap(%L, %L)$q$, c, tests.tr_k(r, 't1'))) ->> 'code', 'RATE_LIMITED',
                 'the 7th bootstrap within the hour: RATE_LIMITED');
end $$;

-- ------------------------------------------------------------------ 02 delta
create or replace function tests.test_pos_bd_02_delta()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pbd02@x.test'); c uuid := tests.tr_k(r, 'company'); v_since timestamptz; o jsonb; v_issue uuid; i1 jsonb;
begin
  -- an issue opened before the device's last delta
  i1 := tests.pos_inv(r, 't1', 1, jsonb_build_array(tests.pos_l(tests.tr_k(r, 'ci'), 1, 4000)), 4000);
  perform tests.as_postgres();
  update public.items set is_active = false where id = tests.tr_k(r, 'ci');
  v_issue := (tests.pos_sync(r, 'cash_u', 't1', jsonb_build_object('invoices', jsonb_build_array(i1))) -> 'results' -> 0 ->> 'issue_id')::uuid;

  perform tests.as_postgres();
  insert into public.item_barcodes (company_id, item_id, item_unit_id, barcode)
  select c, u.item_id, u.id, 'BC-B1' from public.item_units u where u.company_id = c and u.item_id = tests.tr_k(r, 'bi') and u.factor = 1;
  o := tests.pos_dl(r, 'cash_u', 't1', clock_timestamp());
  return next is(jsonb_array_length(o -> 'items'), 0, 'nothing changed since now: no items');
  return next ok(o ? 'server_time' and o ? 'users' and o ? 'taxes', 'server_time, users and taxes are always sent');

  v_since := clock_timestamp();
  perform tests.as_postgres();
  insert into public.item_prices (company_id, price_list_id, item_id, item_unit_id, price)
  select c, l.id, u.item_id, u.id, 123 from public.price_lists l join public.item_units u on u.company_id = l.company_id
   where l.company_id = c and l.is_default and u.item_id = tests.tr_k(r, 'a');
  delete from public.item_barcodes where item_id = tests.tr_k(r, 'bi');
  update public.items set is_active = true where id = tests.tr_k(r, 'ci');
  perform tests.as_user(tests.tr_k(r, 'user'));
  perform public.exchange_rate_set(c, 'USD', 2700);
  perform public.sync_issue_resolve(c, v_issue, 'retry');

  o := tests.pos_dl(r, 'cash_u', 't1', v_since);
  return next is((select string_agg(x ->> 'code', ' ' order by x ->> 'code' collate "C") from jsonb_array_elements(o -> 'items') x), 'A1 B1 C1',
                 'the changed items: a price, a deleted barcode, an item reactivated');
  return next is((select sum(jsonb_array_length(u -> 'barcodes'))::int from jsonb_array_elements(o -> 'items') x, jsonb_array_elements(x -> 'units') u
                   where x ->> 'code' = 'B1'), 0, 'the deleted barcode is gone from the item');
  return next is((select (p ->> 'price')::numeric from jsonb_array_elements(o -> 'items') x, jsonb_array_elements(x -> 'units') u, jsonb_array_elements(u -> 'prices') p
                   where x ->> 'code' = 'A1'), 123::numeric, 'the new price is in the item');
  return next is((o -> 'rates' ->> 'USD')::numeric, 2700::numeric, 'the delta carries the new rate');
  return next is((select x ->> 'status' from jsonb_array_elements(o -> 'issues') x where x ->> 'client_uuid' = i1 ->> 'client_uuid'), 'resolved',
                 'the resolved issue, by client_uuid');
  return next ok(o::text !~* '"[a-z_]*(cost|margin|profit|stock_value|value_base)[a-z_]*"', 'no cost in the delta');
  perform tests.as_postgres();
  update public.pos_terminals set status = 'revoked' where id = tests.tr_k(r, 't1');
  perform tests.as_user(tests.tr_k(r, 'cash_u'));
  return next is(tests.inv_err(format($q$select public.pos_delta(%L, %L, now())$q$, c, tests.tr_k(r, 't1'))) ->> 'code', 'TERMINAL_NOT_ACTIVE',
                 'a revoked terminal: TERMINAL_NOT_ACTIVE');
end $$;

-- ------------------------------------------------------------------ 03 categories (migration 20270113000024): the till's filter chips
create or replace function tests.test_pos_bd_03_categories()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('pbd03@x.test'); c uuid := tests.tr_k(r, 'company'); o jsonb; v_food uuid; v_grain uuid; v_old uuid; v_since timestamptz;
begin
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next ok(o ? 'categories' and jsonb_typeof(o -> 'categories') = 'array', 'the bootstrap carries categories (an array)');
  perform tests.as_postgres();
  insert into public.item_categories (company_id, name_ar, name_en) values (c, 'مواد غذائية', 'Food') returning id into v_food;
  insert into public.item_categories (company_id, parent_id, name_ar) values (c, v_food, 'حبوب') returning id into v_grain;
  insert into public.item_categories (company_id, name_ar, is_active) values (c, 'قديم', false) returning id into v_old;
  update public.items set category_id = v_grain where id = tests.tr_k(r, 'a');
  o := tests.pos_boot(r, 'cash_u', 't1');
  return next is((select x from jsonb_array_elements(o -> 'categories') x where x ->> 'id' = v_grain::text),
                 jsonb_build_object('id', v_grain, 'name_ar', 'حبوب', 'name_en', null, 'parent_id', v_food),
                 'a category: id, names and its parent');
  return next is((select x ->> 'name_en' from jsonb_array_elements(o -> 'categories') x where x ->> 'id' = v_food::text), 'Food', '... a top category');
  return next ok(not exists (select 1 from jsonb_array_elements(o -> 'categories') x where x ->> 'id' = v_old::text), 'an inactive category is not sent');
  return next is((select x ->> 'category_id' from jsonb_array_elements(o -> 'items') x where x ->> 'id' = r ->> 'a'), v_grain::text,
                 'the item carries its category');
  return next ok(o -> 'categories' <> '[]'::jsonb and (o -> 'categories')::text !~* '(cost|margin|profit|qty)', 'names only');
  v_since := (o ->> 'server_time')::timestamptz;
  o := tests.pos_dl(r, 'cash_u', 't1', v_since);
  return next ok((select count(*) from jsonb_array_elements(o -> 'categories') x where x ->> 'id' in (v_food::text, v_grain::text)) = 2,
                 'the delta carries the categories in full (the common part)');
end $$;
