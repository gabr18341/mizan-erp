-- T013 PR 3: the account 1156 and who reads a claim.
--   cla_01 the chart; the engine's own account, pinned both ways; no manual line, no opening row; a mapping changed by hand after the claim
--   cla_02 the backfill: twice, on a company whose 1156 is taken, and on one with no free number (a node test keeps the block identical to the migrations')
--   cla_03 the storekeeper: not a row, a figure or a word of a claim, in any answer he can open; the other roles; the audit log
create or replace function tests.test_cla_01_account()
returns setof text language plpgsql as $t$
declare
  r jsonb := tests.rcp_new('cla01@x.test'); c uuid := tests.tr_k(r, 'company'); k uuid := tests.acc_id(c, 'supplier_claims'); o uuid; v uuid; m uuid; e jsonb;
  so constant jsonb := '[{"field":"account_id","code":"system_only"}]';
begin
  return next is((select concat_ws(':', a.code, p.code, a.type, a.normal_balance, a.is_group, a.is_control, a.is_cost_sensitive, a.name_ar, a.name_en) from public.accounts a join public.accounts p on p.id = a.parent_id where a.id = k), '1156:115:asset:debit:f:t:t:مطالبات على الموردين:Claims on Suppliers', '1156 under 115');
  perform tests.set_claims(tests.tr_k(r, 'user'));
  e := tests.inv_err(format($q$select public.journal_save_draft(%L, %L::jsonb)$q$, c, jsonb_build_object('entry_date', tests.dd_today(), 'branch_id', r ->> 'main',
         'lines', jsonb_build_array(jsonb_build_object('account_id', k, 'debit', 5), jsonb_build_object('account_id', tests.acc_id(c, 'cash'), 'credit', 5)))));
  return next ok(e -> 'detail' -> 'errors' @> '[{"field":"account_id","code":"control_account"}]', 'no manual line');
  return next ok(public.opening_balances_validate(c, jsonb_build_array(jsonb_build_object('account_code', '1156', 'debit', 50)))::text like '%control_account%', 'no opening row');
  o := (public.account_upsert(c, jsonb_build_object('code', '1159', 'name_ar', 'مطالبات أخرى', 'type', 'asset', 'parent_id', (select id from public.accounts where company_id = c and code = '115'))) ->> 'id')::uuid;
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'supplier_claims', %L)$q$, c, o)) -> 'detail' -> 'errors', so, 'its key goes to no other account');
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'supplier_claims', %L, %L)$q$, c, o, r ->> 'main')) -> 'detail' -> 'errors', so, '... nor for one branch');
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'supplier_claims', %L)$q$, c, tests.acc_id(c, 'purchases_in_transit'))) -> 'detail' -> 'errors', so, '... nor to the purchases on the way');
  return next is(tests.inv_err(format($q$select public.account_mapping_set(%L, 'goods_in_transit', %L)$q$, c, k)) -> 'detail' -> 'errors', so, 'and no other key to it');
  return next lives_ok(format($q$select public.account_mapping_set(%L, 'supplier_claims', %L)$q$, c, k), 'its key on itself changes nothing');
  -- support moves the mapping behind the RPC between the claim and its settlement: the claim's own account is emptied
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(tests.tr_k(r, 'x'), 10, 100))); m := tests.clm_new(r, v, '[[1, 3]]');
  update public.account_mappings set account_id = o where company_id = c and key = 'supplier_claims';
  perform tests.clm_settle(r, tests.clm_spl(m, 'accepted', 100)); perform tests.clm_settle(r, tests.clm_spl(m, 'rejected'));
  return next is((select (trim_scale(sum(l.debit)), trim_scale(sum(l.credit)), (select count(*) from public.journal_lines where account_id = o))::text from public.journal_lines l where l.account_id = k), '(300,300,0)', 'the account is read once, at the claim');
end $t$;

create or replace function tests.cla_backfill()
returns void language plpgsql as $f$
begin
  perform tests.as_postgres();
  execute $b$
-- ==== BEGIN BACKFILL T13-1156 ====
do $$
declare
  r record;
  v_code text;
  v_id uuid;
begin
  for r in select g.company_id, g.id as parent_id, a.id as account_id
             from public.accounts g
             left join public.accounts a on a.company_id = g.company_id and a.system_key = 'supplier_claims'
            where g.code = '115' and g.is_group
              and (a.id is null or not exists (select 1 from public.account_mappings m
                                                where m.company_id = g.company_id and m.key = 'supplier_claims' and m.branch_id is null))
            order by g.company_id loop
    v_id := r.account_id;
    if v_id is null then
      select min(c.code) into v_code from unnest(array['1156', '1157', '1158', '1159']) as c(code)
       where not exists (select 1 from public.accounts x where x.company_id = r.company_id and x.code = c.code);
      if v_code is null then
        raise exception 'T13: company % has no free code from 1156 to 1159 for the claims on suppliers', r.company_id;
      end if;
      insert into public.accounts (company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive)
      select r.company_id, r.parent_id, v_code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive
        from private.coa_templates t where t.activity_type = 'supermarket' and t.system_key = 'supplier_claims'
      returning id into v_id;
    end if;
    insert into public.account_mappings (company_id, branch_id, key, account_id) values (r.company_id, null, 'supplier_claims', v_id)
    on conflict (company_id, key) where branch_id is null do nothing;
  end loop;
end $$;
-- ==== END BACKFILL T13-1156 ====
$b$;
end $f$;
create or replace function tests.test_cla_02_backfill()
returns setof text language plpgsql as $t$
declare c uuid := (tests.acc_new_company('cla02@x.test', 'other') ->> 'company')::uuid; n bigint; v_own uuid; i int;
begin
  perform tests.as_postgres();
  delete from public.account_mappings where company_id = c and key = 'supplier_claims'; delete from public.accounts where company_id = c and system_key = 'supplier_claims';
  insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (c, (select id from public.accounts where company_id = c and code = '115'), '1156', 'ذمم أخرى', 'asset', 'debit') returning id into v_own;
  perform tests.cla_backfill();
  return next is((select code || normal_balance || is_control || is_cost_sensitive from public.accounts where company_id = c and system_key = 'supplier_claims'), '1157debittruetrue', 'ours takes the next free code');
  return next is((select code || name_ar || is_control || is_cost_sensitive || coalesce(system_key, '-') from public.accounts where id = v_own), '1156ذمم أخرىfalsefalse-', 'theirs is as it was');
  return next is(private.mapped_account(c, null, 'supplier_claims'), tests.acc_id(c, 'supplier_claims'), 'mapped');
  select count(*) into n from audit.log;
  perform tests.cla_backfill();
  return next is((select count(*) from audit.log), n, 'a second run writes nothing');
  delete from public.account_mappings where company_id = c and key = 'supplier_claims'; perform tests.cla_backfill();
  return next is((select count(*)::int from public.accounts where company_id = c and code in ('1156', '1157', '1158', '1159')), 2, 'the mapping alone is missing: no second account');
  delete from public.account_mappings where company_id = c and key = 'supplier_claims'; delete from public.accounts where company_id = c and system_key = 'supplier_claims';
  for i in 1157 .. 1159 loop insert into public.accounts (company_id, parent_id, code, name_ar, type, normal_balance) values (c, (select id from public.accounts where company_id = c and code = '115'), i::text, 'ذمم', 'asset', 'debit'); end loop;
  return next throws_like('select tests.cla_backfill()', format('T13: company %s has no free code%%', c), 'no free code: the file stops and names the company');
end $t$;

-- an answer without its ids, so that a figure is looked for in what a person reads
create or replace function tests.cla_plain(p jsonb) returns text language sql immutable as $$ select regexp_replace(regexp_replace(p::text, '"cost_visible": false|"totals": \{"lines": \d+, "invoices": \d+\}', '', 'g'), '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}', '#', 'g') $$;
create or replace function tests.test_cla_03_who_reads()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.rcp_new('cla03@x.test'); c uuid := tests.tr_k(r, 'company'); x uuid := tests.tr_k(r, 'x'); v uuid; n uuid; k uuid; a jsonb; t text; q record; ac uuid; e jsonb; nd date := tests.dd_today() - 1;
  words constant text := '733|7337|2201|2210|77\.1|CLM|PRT|claim|short_reason|damaged|missing|value|cost_|price|total|amount|"net"|"rate"|goods_|expense|مطالبة';
begin
  v := tests.lat_buy(r, jsonb_build_array(tests.pin_l(x, 10, 733.77)), jsonb_build_object('invoice_date', nd, 'extra_costs', '[{"amount": 77.1, "paid_by": "supplier"}]'::jsonb));
  n := (tests.lat_npost(r, 'km_u', tests.lat_np(r, v, '[[1, 4]]')) ->> 'id')::uuid;
  k := tests.clm_new(r, v, '[[1, 3, {"reason": "damaged"}]]'); perform tests.clm_settle(r, tests.clm_spl(k, 'accepted', 700)); perform tests.clm_cancel(r, tests.clm_new(r, v, '[[1, 1]]'));
  perform tests.as_postgres(); ac := tests.create_user('cla03a@x.test'); perform tests.add_member(c, ac, 'accountant', null); r := r || jsonb_build_object('ac', ac);
  -- what he opens: the goods still to come, the list, the slips, a receipt refused after a cancelled claim, a receipt of more than is left
  perform tests.as_user(tests.tr_k(r, 'km_u'));
  a := public.receipt_load(c, v); t := tests.cla_plain(a);
  return next is(concat_ws(' ', a #>> '{warehouses,0,lines,0,received}', a #>> '{warehouses,0,lines,0,short}', a #>> '{warehouses,0,lines,0,remaining}'), '4 3 3', 'the storekeeper sees that 3 are closed');
  t := t || tests.cla_plain(public.report_unreceived_purchases(c)) || tests.cla_plain(public.report_stock_slips(c, jsonb_build_object('source_id', v, 'lines', true)));
  e := tests.lat_nerr(r, 'km_u', tests.lat_np(r, v, '[[1, 1]]', jsonb_build_object('note_date', nd)));
  return next is((e #>> '{detail,errors,0,code}', e #>> '{detail,errors,0,what}', e #>> '{detail,errors,0,date}'), ('before_cost_change'::text, 'cost'::text, tests.dd_today()::text), 'ref 19 after a cancelled claim: the day, and `cost`');
  t := t || tests.cla_plain(e - 'code') || tests.cla_plain(tests.lat_nerr(r, 'km_u', tests.lat_np(r, v, '[[1, 9]]')));
  return next is((select string_agg(distinct m[1], ',') from regexp_matches(replace(replace(t, 'before_cost_change', ''), '"what": "cost"', ''), '(' || words || ')', 'g') m), null, 'no figure, no word of money or of a claim in any of it');
  t := '';
  for q in select * from (values ('purchase_claim_post(%1$L, %2$L::jsonb)', tests.clm_pl(v, '[[1, 1]]')::text), ('purchase_claim_settle(%1$L, %2$L::jsonb)', tests.clm_spl(k, 'accepted')::text), ('purchase_claim_cancel(%1$L, %2$L, ''س'', gen_random_uuid())', k::text),
             ('purchase_claim_settlement_cancel(%1$L, %2$L, ''س'', gen_random_uuid())', (select id::text from public.purchase_claim_settlements where claim_id = k))) z(f, p) loop
    perform tests.as_user(tests.tr_k(r, 'km_u')); t := t || (tests.inv_err('select public.' || format(q.f, c, q.p)) ->> 'code') || ' ';
    perform tests.as_user(tests.tr_k(r, 'cash_u')); t := t || (tests.inv_err('select public.' || format(q.f, c, q.p)) ->> 'code') || ' ';
    perform tests.as_user(tests.tr_k(r, 'mgr_u')); t := t || case when tests.inv_err('select public.' || format(q.f, c, q.p)) ->> 'code' = 'INSUFFICIENT_PERMISSION' then 'no ' else 'may ' end; perform tests.as_postgres();
  end loop;
  return next is(t, repeat('INSUFFICIENT_PERMISSION INSUFFICIENT_PERMISSION may ', 4), 'the four calls: not the storekeeper nor the cashier; a branch manager may');
  for q in select * from (values ('user', true), ('mgr_u', true), ('ac', true), ('km_u', false), ('kb_u', false), ('cash_u', false)) z(who, sees) loop
    return next is((tests.po_count(r, q.who, 'purchase_claims') > 0, tests.po_count(r, q.who, 'purchase_claim_lines') > 0, tests.po_count(r, q.who, 'purchase_claim_settlements') > 0, tests.po_count(r, q.who, 'purchase_cost_spreads') > 0, tests.po_count(r, q.who, 'item_value_shifts') > 0),
      (q.sees, q.sees, q.sees, q.sees, q.sees), format('%s %s the claims and what they moved', q.who, case when q.sees then 'reads' else 'does not read' end));
  end loop;
  perform tests.as_user(tests.tr_k(r, 'user')); perform public.role_override_set(c, 'accountant', 'inventory.cost.view', false);
  return next is((tests.po_count(r, 'ac', 'purchase_claims'), tests.po_count(r, 'ac', 'item_value_shifts')), (0, 0), 'without the cost view an accountant reads neither');
  perform tests.as_user(tests.tr_k(r, 'ac')); return next is(public.audit_log_list(c, '{"limit": 200}')::text ~ 'claim|CLM', false, 'nor in the audit log');
  perform tests.as_user(tests.tr_k(r, 'user')); a := public.audit_log_list(c, '{"limit": 200}');
  -- the events by their name: the name of a table holds the same words
  return next is((select string_agg(distinct z.j #>> '{}', ' ' order by z.j #>> '{}') from jsonb_path_query(a, '$.**.action') z(j) where z.j #>> '{}' like 'purchase_claim%'),
    'purchase_claim_cancel purchase_claim_post purchase_claim_settle', '... where the owner finds the events');
  perform tests.as_postgres();
end $$;
