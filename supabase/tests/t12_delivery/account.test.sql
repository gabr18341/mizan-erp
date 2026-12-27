-- T012 file 1: the account of the goods sold and not delivered (migration 20270126000001).
--   dla_01 a new company of every activity has it: contra, control, cost-sensitive, mapped
--   dla_02 nobody posts to it by hand, opens it, maps it elsewhere, renumbers or stops it
--   dla_03 the backfill: a company's own 1143 is never touched, ours takes the next free code; a second run writes nothing; no free code stops it
-- Helpers: tests.acc_new_company / acc_id (accounts), tests.ca_code (control_accounts), tests.inv_err (inventory/catalog).

create or replace function tests.test_dla_01_the_account()
returns setof text language plpgsql as $t$
declare v_act text; c uuid;
begin
  foreach v_act in array array['supermarket', 'wholesale', 'other'] loop
    c := (tests.acc_new_company('dla1' || v_act || '@x.test', v_act) ->> 'company')::uuid;
    perform tests.as_postgres();
    return next is((select a.code || ':' || p.code || ':' || a.type || ':' || a.normal_balance || ':' || a.is_group || ':' || a.is_control || ':' || a.is_cost_sensitive || ':' || a.name_ar
                      from public.accounts a join public.accounts p on p.id = a.parent_id where a.company_id = c and a.system_key = 'inventory_undelivered'),
      '1143:114:asset:credit:false:true:true:بضاعة مباعة لم تُسلَّم', v_act || ': 1143 under 114');
    return next is(private.mapped_account(c, null, 'inventory_undelivered'), tests.acc_id(c, 'inventory_undelivered'), v_act || ': its key points at it');
  end loop;
end $t$;

create or replace function tests.test_dla_02_the_engine_owns_it()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.acc_new_company('dla2@x.test', 'wholesale'); c uuid := (r ->> 'company')::uuid; k uuid := tests.acc_id(c, 'inventory_undelivered'); x uuid; e jsonb;
  so constant jsonb := '[{"field":"account_id","code":"system_only"}]';
begin
  perform tests.set_claims((select user_id from public.company_members where company_id = c and role = 'owner'));
  e := tests.inv_err(format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('entry_date', tests.dd_today(), 'branch_id', (select id from public.branches where company_id = c limit 1),
         'lines', jsonb_build_array(jsonb_build_object('account_id', k, 'credit', 5), jsonb_build_object('account_id', tests.acc_id(c, 'cash'), 'debit', 5)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"account_id","code":"control_account"}]', 'no manual line: ' || e::text);
  e := public.opening_balances_validate(c, jsonb_build_array(jsonb_build_object('account_code', '1143', 'credit', 50)));
  return next ok(e::text like '%control_account%', 'no opening row: ' || e::text);
  x := (public.account_upsert(c, jsonb_build_object('code', '1148', 'name_ar', 'مخزن آخر', 'type', 'asset', 'parent_id', tests.ca_code(c, '114'))) ->> 'id')::uuid;
  e := tests.inv_err(format($q$select public.account_mapping_set(%L, 'inventory_undelivered', %L)$q$, c, x));
  return next is(e -> 'detail' -> 'errors', so, 'its key goes to no other account');
  e := tests.inv_err(format($q$select public.account_mapping_set(%L, 'inventory', %L)$q$, c, k));
  return next is(e -> 'detail' -> 'errors', so, 'and no other key to it');
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'inventory_undelivered', %L)$q$, c, k), 'its key on itself changes nothing');
  e := tests.inv_err(format($q$select public.account_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', k, 'code', '1149')));
  return next is(e -> 'detail' -> 'errors', '[{"field":"code","code":"system"}]'::jsonb, 'its code stays');
  e := tests.inv_err(format($q$select public.account_deactivate(%L, %L)$q$, c, k));
  return next ok(e ->> 'code' is not null, 'it is never stopped: ' || e::text);
  return next lives_ok(format($q$select public.account_upsert(%L, %L::jsonb)$q$, c, jsonb_build_object('id', k, 'name_ar', 'بضاعة العملاء')), 'its name may change');
  perform tests.as_postgres();
end $t$;

-- the block of the migration (a node test keeps the two identical)
create or replace function tests.dla_backfill()
returns void language plpgsql as $f$
begin
  perform tests.as_postgres();
  execute $b$
-- ==== BEGIN BACKFILL T12-1143 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'inventory_undelivered'
            where g.code = '114' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'inventory_undelivered' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1143', '1144', '1145', '1146', '1147', '1148', '1149']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T12: company % has no free code from 1143 to 1149 for the goods sold and not delivered', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'inventory_undelivered'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'inventory_undelivered', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T12-1143 ====
$b$;
end $f$;

create or replace function tests.test_dla_03_backfill()
returns setof text language plpgsql as $t$
declare
  c uuid := (tests.acc_new_company('dla3@x.test', 'other') ->> 'company')::uuid; n bigint; v_own uuid; i int;
begin
  perform tests.as_postgres();
  -- the company as it was before the release (and before T013's 1144), with an account of its own under the code
  delete from public.account_mappings where company_id = c and key = 'purchases_in_transit';
  delete from public.accounts where company_id = c and system_key = 'purchases_in_transit';
  delete from public.account_mappings where company_id = c and key = 'inventory_undelivered';
  delete from public.accounts where company_id = c and system_key = 'inventory_undelivered';
  insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (c, tests.ca_code(c, '114'), '1143', 'مخزن الشمال', 'asset', 'debit') returning id into v_own;
  perform tests.dla_backfill();
  return next is((select code || normal_balance || is_control || is_cost_sensitive from public.accounts where company_id = c and system_key = 'inventory_undelivered'), '1144credittruetrue', 'ours takes the next free code');
  return next is((select code || name_ar || normal_balance || is_control || is_cost_sensitive || coalesce(system_key, '-') from public.accounts where id = v_own), '1143مخزن الشمالdebitfalsefalse-', 'theirs is as it was');
  return next is(private.mapped_account(c, null, 'inventory_undelivered'), tests.acc_id(c, 'inventory_undelivered'), 'mapped');
  select count(*) into n from audit.log;
  perform tests.dla_backfill();
  return next is((select count(*) from audit.log), n, 'a second run writes nothing');
  return next is((select count(*)::int from public.accounts where company_id = c and code like '114_'), 4, 'no second account');
  delete from public.account_mappings where company_id = c and key = 'inventory_undelivered';
  delete from public.accounts where company_id = c and system_key = 'inventory_undelivered';
  for i in 1144 .. 1149 loop
    insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (c, tests.ca_code(c, '114'), i::text, 'مخزن', 'asset', 'debit');
  end loop;
  return next throws_like('select tests.dla_backfill()', format('T12: company %s has no free code%%', c), 'no free code: the file stops and names the company');
end $t$;
