-- CI job db-upgrade, step 3 (final review C1): after the T002 migrations ran on the T001 database seeded by
-- seed-t001.sql, the company has the full accounting setup a new company gets from onboarding. Any failed check raises,
-- so psql (ON_ERROR_STOP) fails the job. The job runs this file twice: after the migrations and after running the
-- backfill (20261215000008) a second time; together with the fingerprint comparison this proves the re-run changes nothing.
\set ON_ERROR_STOP 1

do $$
declare
  v_c uuid := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b1');
  v_owner constant uuid := '00000000-0000-4000-8000-0000000000a1';
  v_main uuid := (select branch_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b1');
  v_n int;
  v_m int;
  v_tmpl int;
  v_1111 uuid;
  v_today date;
  v_created timestamptz;
  v_w uuid;
  v_s uuid;
  v_detail text;
  r record;
  j jsonb;
begin
  if v_c is null then
    raise exception 'upgrade: the seeded company is missing';
  end if;

  -- chart: the supermarket template ('other' uses it), every row once, plus the box account of each extra branch
  select count(*) into v_n from public.accounts where company_id = v_c;
  select count(*) into v_tmpl from private.coa_templates where activity_type = 'supermarket';
  if v_n <> v_tmpl + (select count(*) from public.branches where company_id = v_c) - 1 then
    raise exception 'upgrade: % accounts, template has % (+ one box per extra branch)', v_n, v_tmpl;
  end if;
  if exists (select 1 from private.coa_templates t
              where t.activity_type = 'supermarket'
                and not exists (select 1 from public.accounts a
                                 left join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id
                                 where a.company_id = v_c and a.code = t.code and a.name_ar = t.name_ar and a.type = t.type
                                   and a.is_group = t.is_group and a.normal_balance = t.normal_balance
                                   and a.system_key is not distinct from t.system_key
                                   and p.code is not distinct from t.parent_code)) then
    raise exception 'upgrade: the chart differs from the template';
  end if;

  -- 28 system keys once each, 28 company-level mappings each on its own system account
  select count(*), count(distinct system_key) into v_n, v_m from public.accounts where company_id = v_c and system_key is not null;
  if v_n <> 28 or v_m <> 28 then
    raise exception 'upgrade: % system accounts / % distinct keys (expected 28)', v_n, v_m;
  end if;
  select count(*) into v_n from public.account_mappings m
    join public.accounts a on a.company_id = m.company_id and a.id = m.account_id and a.system_key = m.key
   where m.company_id = v_c and m.branch_id is null;
  if v_n <> 28 or (select count(*) from public.account_mappings where company_id = v_c and branch_id is null) <> 28 then
    raise exception 'upgrade: % company-level mappings on their system accounts (expected 28)', v_n;
  end if;

  -- 12 open monthly periods for the current year (company time zone)
  select (now() at time zone c.timezone)::date, c.created_at into v_today, v_created from public.companies c where c.id = v_c;
  select count(*) into v_n from public.fiscal_periods p
    join public.fiscal_years y on y.company_id = p.company_id and y.id = p.fiscal_year_id
   where p.company_id = v_c and y.start_date = make_date(extract(year from v_today)::int, 1, 1) and p.status = 'open';
  if v_n <> 12 then
    raise exception 'upgrade: % open periods in the current year (expected 12)', v_n;
  end if;

  -- one SDG cash box per branch (3, one inactive branch included), each on its own leaf under 111
  v_1111 := (select id from public.accounts where company_id = v_c and system_key = 'cash');
  select count(*) into v_n from public.cash_accounts c where c.company_id = v_c;
  if v_n <> 3 or (select count(distinct branch_id) from public.cash_accounts where company_id = v_c) <> 3
     or (select count(distinct account_id) from public.cash_accounts where company_id = v_c) <> 3 then
    raise exception 'upgrade: % boxes (expected 3 on 3 branches and 3 accounts)', v_n;
  end if;
  if exists (select 1 from public.cash_accounts c
               join public.accounts a on a.company_id = c.company_id and a.id = c.account_id
               join public.accounts g on g.company_id = a.company_id and g.id = a.parent_id
              where c.company_id = v_c
                and not (c.kind = 'cash' and c.currency = 'SDG' and a.currency = 'SDG' and not a.is_group and g.code = '111')) then
    raise exception 'upgrade: a box is not an SDG leaf under 111';
  end if;
  if (select account_id from public.cash_accounts where company_id = v_c and branch_id = v_main) is distinct from v_1111 then
    raise exception 'upgrade: the main branch box is not 1111';
  end if;
  for r in select b.id, b.name_ar, c.account_id, c.name from public.branches b
             left join public.cash_accounts c on c.company_id = b.company_id and c.branch_id = b.id
            where b.company_id = v_c loop
    if r.account_id is null then
      raise exception 'upgrade: branch % has no box', r.name_ar;
    end if;
    -- every branch resolves 'cash' to its own box; the extra branches through a branch-level mapping
    if private.mapped_account(v_c, r.id, 'cash') <> r.account_id then
      raise exception 'upgrade: branch % does not resolve cash to its box', r.name_ar;
    end if;
    if r.id <> v_main and (not exists (select 1 from public.account_mappings m where m.company_id = v_c and m.branch_id = r.id
                                         and m.key = 'cash' and m.account_id = r.account_id)
                           or r.name <> 'خزينة ' || r.name_ar) then
      raise exception 'upgrade: branch % box has no branch-level cash mapping or a wrong name', r.name_ar;
    end if;
  end loop;

  -- the onboarding rate became the first exchange rate, effective at the company's creation
  if (select count(*) from public.exchange_rates where company_id = v_c) <> 1
     or not exists (select 1 from public.exchange_rates where company_id = v_c and currency = 'USD' and rate = 2500.5
                       and effective_at = v_created) then
    raise exception 'upgrade: expected one USD rate 2500.5 effective at the company creation';
  end if;

  -- the backfill wrote audit rows (no user: user_id null) for what it inserted
  if (select count(*) from audit.log where company_id = v_c and table_name = 'accounts' and action = 'insert') < v_tmpl then
    raise exception 'upgrade: chart inserts not audited';
  end if;

  -- the owner can run a report: every accounting RPC finds its setup
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  j := public.report_trial_balance(v_c, '{}'::jsonb);
  if j is null or jsonb_typeof(j) <> 'object' then
    raise exception 'upgrade: report_trial_balance returned %', j;
  end if;
  perform set_config('request.jwt.claims', '', true);

  -- T003 Task 1: the backfill of 20261218000001 gave the company what onboarding gives a new one: «قطاعي» (the default) and
  -- «جملة», and the five starting units; and the catalog RPCs work on it (the owner creates an item with a carton and a barcode)
  select count(*) into v_n from public.price_lists where company_id = v_c;
  if v_n <> 2 or (select count(*) from public.price_lists where company_id = v_c and is_default) <> 1
     or (select name_ar from public.price_lists where company_id = v_c and is_default) <> 'قطاعي'
     or not exists (select 1 from public.price_lists where company_id = v_c and name_ar = 'جملة' and not is_default and is_active) then
    raise exception 'upgrade: % price lists (expected قطاعي as default and جملة)', v_n;
  end if;
  select count(*) into v_n from public.units where company_id = v_c;
  if v_n <> 5
     or (select string_agg(name_ar, ',' order by name_ar) from public.units where company_id = v_c)
        is distinct from (select string_agg(x, ',' order by x) from unnest(array['حبة', 'كرتونة', 'كيلو', 'جرام', 'لتر']) x) then
    raise exception 'upgrade: % units (expected حبة, كرتونة, كيلو, جرام, لتر)', v_n;
  end if;
  if (select count(*) from audit.log where company_id = v_c and table_name = 'price_lists' and action = 'insert') <> 2
     or (select count(*) from audit.log where company_id = v_c and table_name = 'units' and action = 'insert') <> 5 then
    raise exception 'upgrade: price list / unit inserts not audited exactly once';
  end if;
  -- the probe runs in a sub-transaction that is rolled back (a special exception), so the data the fingerprint covers does not change
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  begin
    j := public.item_upsert(v_c, jsonb_build_object(
      'code', 'UP-1', 'name_ar', 'صنف الترقية', 'kind', 'stock', 'price_currency', 'SDG',
      'base_unit_id', (select id from public.units where company_id = v_c and name_ar = 'حبة'),
      'units', jsonb_build_array(
        jsonb_build_object('unit_id', (select id from public.units where company_id = v_c and name_ar = 'حبة'), 'factor', 1, 'barcodes', jsonb_build_array('UPBC1')),
        jsonb_build_object('unit_id', (select id from public.units where company_id = v_c and name_ar = 'كرتونة'), 'factor', 24, 'barcodes', jsonb_build_array('UPBC24'))),
      'prices', jsonb_build_array(jsonb_build_object(
        'price_list_id', (select id from public.price_lists where company_id = v_c and is_default),
        'unit_id', (select id from public.units where company_id = v_c and name_ar = 'كرتونة'), 'price', 1200))));
    j := public.item_lookup(v_c, 'UPBC24', v_main);
    if jsonb_array_length(j -> 'items') <> 1
       or (select (u -> 'price' ->> 'amount')::numeric from jsonb_array_elements(j -> 'items' -> 0 -> 'units') u
            where (u ->> 'factor')::numeric = 24) is distinct from 1200 then
      raise exception 'upgrade: item_lookup did not find the carton price: %', j;
    end if;
    raise exception 'probe rolled back' using errcode = 'P0002';
  exception when sqlstate 'P0002' then
    null;
  end;
  perform set_config('request.jwt.claims', '', true);
  if exists (select 1 from public.items where company_id = v_c) then
    raise exception 'upgrade: the probe item was not rolled back';
  end if;

  -- T003 Task CA: the backfill of 20261218000002 flagged the template's control accounts and nothing else. The 'other'
  -- company (supermarket template): 1131 / 1141 / 2111 (the system accounts ar / inventory / ap), no 1133. The wholesale
  -- company (request b2): the same three plus 1133 under 113.
  if (select string_agg(a.code, ',' order by a.code) from public.accounts a where a.company_id = v_c and a.is_control)
       is distinct from '1131,1141,1143,1144,1156,2111'
     or (select count(*) from public.accounts a where a.company_id = v_c and a.is_control and a.system_key in ('ar', 'inventory', 'ap', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims')) <> 6 then
    raise exception 'upgrade: control accounts of the other company are not exactly 1131, 1141, 1143, 1144, 1156, 2111';
  end if;
  v_w := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b2');
  if v_w is null or (select activity_type from public.companies where id = v_w) <> 'wholesale' then
    raise exception 'upgrade: the seeded wholesale company is missing';
  end if;
  if (select string_agg(a.code, ',' order by a.code) from public.accounts a where a.company_id = v_w and a.is_control)
       is distinct from '1131,1133,1139,1141,1143,1145,1146,1156,2111,2113'   -- + the accounts its ar / ap / inventory mappings pointed at before the upgrade (R12)
     or not exists (select 1 from public.accounts a join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id
                     where a.company_id = v_w and a.code = '1133' and a.is_control and p.code = '113' and not a.is_group) then
    raise exception 'upgrade: control accounts of the wholesale company are not exactly the template rows + the re-mapped targets';
  end if;
  -- R12: the company that re-mapped before the upgrade (remap-before-ca.sql): 1139 (ar), 2113 (ap), 1143 (inventory, main branch)
  -- are flagged; and in EVERY company each ar / ap / inventory mapping target is a control account, and no other key and no tax
  -- points at one
  if (select count(*) from public.accounts a where a.company_id = v_w and a.code in ('1139', '2113', '1143') and a.is_control) <> 3 then
    raise exception 'upgrade: the re-mapped ar / ap / inventory targets of the wholesale company are not flagged';
  end if;
  if exists (select 1 from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
              where m.key in ('ar', 'ap', 'inventory') and not a.is_control) then
    raise exception 'upgrade: an ar / ap / inventory mapping target is not a control account';
  end if;
  if exists (select 1 from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
              where m.key not in ('ar', 'ap', 'inventory', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims') and a.is_control)
     or exists (select 1 from public.taxes t join public.accounts a on a.company_id = t.company_id and a.id in (t.account_in, t.account_out)
                 where a.is_control) then
    raise exception 'upgrade: a non-party key or a tax points at a control account';
  end if;
  -- every flagged account is a template row with the template's flag; no unflagged template row carries the template's flag
  if exists (select 1 from public.accounts a
              join public.companies c on c.id = a.company_id and c.id in (v_c, v_w)
              left join private.coa_templates t on t.activity_type = case when c.activity_type = 'wholesale' then 'wholesale' else 'supermarket' end
                                               and t.code = a.code and (t.system_key is null or t.system_key is not distinct from a.system_key)   -- its own 1144 is no template row (T013)
             where a.is_control is distinct from (coalesce(t.is_control, false)
                     or exists (select 1 from public.account_mappings m where m.company_id = a.company_id and m.account_id = a.id
                                 and m.key in ('ar', 'ap', 'inventory', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims')))) then
    raise exception 'upgrade: an account differs from its template row in is_control';
  end if;
  -- the rule is live on the upgraded database: a manual line on 1141 is refused for the existing company
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  begin
    perform public.journal_save_draft(v_c, jsonb_build_object('branch_id', v_main, 'entry_date', v_today::text, 'lines', jsonb_build_array(
      jsonb_build_object('account_id', (select id from public.accounts where company_id = v_c and code = '1141'), 'debit', 1))));
    raise exception 'upgrade: a manual line on 1141 was accepted';
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_detail = pg_exception_detail;
    if sqlerrm <> 'VALIDATION_FAILED' or v_detail is null or v_detail not like '%"control_account"%' then
      raise exception 'upgrade: the manual line on 1141 was refused with % / %', sqlerrm, v_detail;
    end if;
  end;
  perform set_config('request.jwt.claims', '', true);

  -- N5 (O37, 20270113000001): the existing companies had no allow_negative_stock key, and BACKFILL N5-1 wrote false into every one of
  -- them (negative stock not allowed by default)
  if (select settings -> 'allow_negative_stock' from public.companies where id = v_c) is distinct from 'false'::jsonb
     or exists (select 1 from public.companies c where not (c.settings ? 'allow_negative_stock')) then
    raise exception 'upgrade: allow_negative_stock must be false on every existing company (BACKFILL N5-1)';
  end if;

  -- T003 Task 3: the stock engine works on the upgraded company (units from the T003-1 backfill, accounts from the T002 backfill,
  -- control accounts from the CA migration). Receipt, issue below zero, receipt: the cost-difference entry must post to the
  -- control account 1141 through the engine and leave the books equal to qty x average. Everything is rolled back at the end.
  begin
    -- the engine checks below were written for the pre-O37 state of the company (key absent = allowed); this block is rolled back
    update public.companies set settings = settings - 'allow_negative_stock' where id = v_c;
    declare
      v_unit uuid := (select id from public.units where company_id = v_c order by created_at, id limit 1);
      v_item uuid := gen_random_uuid();
      v_wh uuid := (select id from public.warehouses where company_id = v_c and kind = 'normal' order by created_at, id limit 1);
      v_br uuid := (select branch_id from public.warehouses where id = (select id from public.warehouses where company_id = v_c and kind = 'normal' order by created_at, id limit 1));
      v_r jsonb;
      v_inv uuid := (select id from public.accounts where company_id = v_c and system_key = 'inventory');
    begin
      insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_item, v_c, 'UPG-STOCK', 'اختبار ترقية', v_unit);
      perform private.apply_stock_move(v_c, v_br, v_wh, v_item, null, 10, 100, 'purchase_receipt', 'upgrade_check', gen_random_uuid(), null, now());
      perform private.apply_stock_move(v_c, v_br, v_wh, v_item, null, -15, null, 'sale', 'upgrade_check', gen_random_uuid(), null, now());
      v_r := private.apply_stock_move(v_c, v_br, v_wh, v_item, null, 10, 130, 'purchase_receipt', 'upgrade_check', gen_random_uuid(), null, now());
      if (select avg_cost_base from public.item_costs where item_id = v_item) <> 130
         or (select sum(qty) from public.stock_balances where item_id = v_item) <> 5 then
        raise exception 'upgrade: the stock engine produced a wrong average or balance';
      end if;
      if not exists (select 1 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                      where l.company_id = v_c and l.account_id = v_inv and e.source_type = 'stock_cost_diff'
                        and e.source_id = (v_r ->> 'move_id')::uuid and l.credit = 150) then
        raise exception 'upgrade: the cost-difference entry did not reach the inventory control account';
      end if;
      -- T003 Task EN (O11): an issue that empties the stock posts the sub-cent residual to the rounding account (5515) through the
      -- engine: 3e8 for 1.00 (A = 0.0000000033) all sold costs round(q x A, 2) = 0.99 and 0.01 goes Dr rounding / Cr inventory
      v_item := gen_random_uuid();
      insert into public.items (id, company_id, code, name_ar, base_unit_id) values (v_item, v_c, 'UPG-RND', 'اختبار تقريب', v_unit);
      perform private.apply_stock_move(v_c, v_br, v_wh, v_item, null, 300000000, null, 'purchase_receipt', 'upgrade_check', gen_random_uuid(), null, now(), 1.00);
      v_r := private.apply_stock_move(v_c, v_br, v_wh, v_item, null, -300000000, null, 'sale', 'upgrade_check', gen_random_uuid(), null, now());
      if (v_r ->> 'cost_amount')::numeric <> -0.99 or (v_r ->> 'rounding_amount')::numeric <> 0.01
         or (select stock_value_base from public.item_costs where item_id = v_item) <> 0 then
        raise exception 'upgrade: the issue to zero did not leave the 0.01 residual and a value of 0';
      end if;
      if not exists (select 1 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                      join public.accounts a on a.id = l.account_id
                      where l.company_id = v_c and e.source_type = 'stock_rounding' and e.source_id = (v_r ->> 'move_id')::uuid
                        and a.system_key = 'rounding' and a.code = '5515' and l.debit = 0.01)
         or not exists (select 1 from public.journal_lines l join public.journal_entries e on e.id = l.entry_id
                         where l.company_id = v_c and e.source_type = 'stock_rounding' and e.source_id = (v_r ->> 'move_id')::uuid
                           and l.account_id = v_inv and l.credit = 0.01) then
        raise exception 'upgrade: the rounding entry did not reach 5515 / the inventory control account';
      end if;
      -- T003 Task EN (O10): when the setting is false the engine refuses the sale; the settings RPC knows the key
      update public.companies set settings = settings || '{"allow_negative_stock": false}'::jsonb where id = v_c;
      begin
        perform private.apply_stock_move(v_c, v_br, v_wh, v_item, null, -1, null, 'sale', 'upgrade_check', gen_random_uuid(), null, now());
        raise exception 'upgrade: a sale below zero was accepted with allow_negative_stock = false';
      exception when sqlstate 'P0001' then
        if sqlerrm <> 'INSUFFICIENT_STOCK' then
          raise exception 'upgrade: the refused sale said % instead of INSUFFICIENT_STOCK', sqlerrm;
        end if;
      end;
      if pg_get_functiondef('public.company_update_settings(uuid,jsonb)'::regprocedure) not like '%allow_negative_stock%' then
        raise exception 'upgrade: company_update_settings does not know allow_negative_stock';
      end if;
      raise exception using errcode = 'P9998', message = 'rollback the stock check';
    end;
  exception when sqlstate 'P9998' then
    null;
  end;
  if (select count(*) from public.stock_moves) <> 0 then
    raise exception 'upgrade: the stock check left rows behind';
  end if;

  -- T003 Task CC: the backfill of 20261218000005 flagged the accounts of the five cost keys (inventory, cogs, goods_in_transit,
  -- inventory_loss, inventory_adjust) and every current mapping target of those keys, in all three seeded companies, one per
  -- activity: 'other' (b1, nothing re-mapped), wholesale (b2: inventory -> 1143 at its main branch since remap-before-ca.sql, goods_in_transit -> 1144) and supermarket (b3: cogs -> 5119 and
  -- inventory_adjust -> 5118 at its main branch; remap-before-cc.sql did the re-mapping before the migration), and nothing else.
  v_s := (select company_id from private.onboarding_requests where request_id = '00000000-0000-4000-8000-0000000000b3');
  if v_s is null or (select activity_type from public.companies where id = v_s) <> 'supermarket' then
    raise exception 'upgrade: the seeded supermarket company is missing';
  end if;
  if (select string_agg(code, ',' order by code) from public.accounts where company_id = v_c and is_cost_sensitive)
       is distinct from '1141,1142,1143,1144,1156,5111,5113,5114,5120,5121,5122,5123,5124,5125,5126,5127,5128,5129'
     or (select string_agg(code, ',' order by code) from public.accounts where company_id = v_w and is_cost_sensitive)
       is distinct from '1141,1142,1143,1144,1145,1146,1156,5111,5113,5114,5120,5121,5122,5123,5124,5125,5126,5127,5128,5129'
     or (select string_agg(code, ',' order by code) from public.accounts where company_id = v_s and is_cost_sensitive)
       is distinct from '1141,1142,1143,1144,1156,5111,5113,5114,5118,5119,5120,5121,5122,5123,5124,5125,5126,5127,5128,5129' then
    raise exception 'upgrade: cost-sensitive accounts are not the template rows of the five cost keys, those of import expenses and the re-mapped targets';
  end if;
  if exists (select 1 from public.accounts a
              where a.is_cost_sensitive is distinct from (
                      coalesce(a.system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims'), false)
                      or exists (select 1 from public.account_mappings m where m.company_id = a.company_id and m.account_id = a.id
                                  and m.key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust'))
                      or a.import_basis is not null)) then
    raise exception 'upgrade: an account differs from its cost keys in is_cost_sensitive';
  end if;
  if (select count(*) from private.coa_templates where is_cost_sensitive) <> 36
     or exists (select 1 from private.coa_templates t where t.is_cost_sensitive is distinct from
                  (coalesce(t.system_key in ('inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust', 'inventory_undelivered', 'purchases_in_transit', 'supplier_claims'), false) or t.import_basis is not null)) then
    raise exception 'upgrade: the template flags are not the five keys and the import expenses of each chart';
  end if;
  -- T013 PR 4b: each company has one customs account, the chart's; the backfill left no row in the log, and the log is on
  if exists (select 1 from unnest(array[v_c, v_w, v_s]) c(id) where (select string_agg(a.code, ',') from public.accounts a where a.company_id = c.id and a.import_customs) is distinct from '5121')
     or (select string_agg(t.activity_type || ' ' || t.code, ',' order by t.activity_type) from private.coa_templates t where t.import_customs) is distinct from 'supermarket 5121,wholesale 5121' then
    raise exception 'upgrade: the customs account is not 5121 and no other in each company and chart';
  end if;
  if exists (select 1 from audit.log where table_name = 'accounts' and action = 'update' and new_data ? 'import_customs')
     or not exists (select 1 from pg_trigger where tgrelid = 'public.accounts'::regclass and tgname = 'audit_accounts' and tgenabled = 'O') then
    raise exception 'upgrade: the customs backfill wrote audit rows, or left the log off';
  end if;
  -- the backfill is silent: no audit row of an update of accounts carries the new column, and no cost_flag_set event exists
  if exists (select 1 from audit.log where table_name = 'accounts' and action = 'update' and new_data ? 'is_cost_sensitive')
     or exists (select 1 from audit.log where action = 'cost_flag_set') then
    raise exception 'upgrade: the cost backfill wrote audit rows';
  end if;
  -- the rule is live on the upgraded database: an accountant whose inventory.cost.view was revoked reads the plain entry only, is
  -- refused the cogs ledger and the statements, and an unrestricted caller (the owner) reads both. Rolled back at the end.
  begin
    declare
      v_u uuid := gen_random_uuid();
      v_cogs uuid := (select id from public.accounts where company_id = v_c and system_key = 'cogs');
      v_inv uuid := (select id from public.accounts where company_id = v_c and system_key = 'inventory');
      v_cash uuid := (select id from public.accounts where company_id = v_c and system_key = 'cash');
      v_sales uuid := (select id from public.accounts where company_id = v_c and system_key = 'sales');
      v_n bigint;
    begin
      insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
      values (v_u, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'cc-probe@upgrade.test', now(), now());
      insert into public.company_members (company_id, user_id, role, all_branches, status) values (v_c, v_u, 'accountant', true, 'active');
      insert into public.company_role_overrides (company_id, role_code, permission, granted) values (v_c, 'accountant', 'inventory.cost.view', false);
      perform private.post_journal(v_c, v_main, v_today, 'upgrade_cc', gen_random_uuid(), 'plain', jsonb_build_array(
        jsonb_build_object('account_id', v_cash, 'debit', 10), jsonb_build_object('account_id', v_sales, 'credit', 10)));
      perform private.post_journal(v_c, v_main, v_today, 'upgrade_cc', gen_random_uuid(), 'cost', jsonb_build_array(
        jsonb_build_object('account_id', v_cogs, 'debit', 7), jsonb_build_object('account_id', v_inv, 'credit', 7)));
      perform set_config('request.jwt.claims', jsonb_build_object('sub', v_u::text, 'role', 'authenticated')::text, true);
      set local role authenticated;
      select count(*) into v_n from public.journal_entries where company_id = v_c and source_type = 'upgrade_cc';
      if v_n <> 1 or (select count(*) from public.journal_lines where company_id = v_c and entry_id in
                        (select id from public.journal_entries where source_type = 'upgrade_cc')) <> 2 then
        raise exception 'upgrade: the restricted accountant reads % entries of the probe (expected the plain one only)', v_n;
      end if;
      reset role;
      begin
        perform public.report_general_ledger(v_c, jsonb_build_object('account_id', v_cogs));
        raise exception 'upgrade: the cogs ledger was served to the restricted accountant';
      exception when sqlstate 'P0001' then
        get stacked diagnostics v_detail = pg_exception_detail;
        if sqlerrm <> 'INSUFFICIENT_PERMISSION' or v_detail is distinct from '{"code": "cost_restricted"}' then
          raise exception 'upgrade: the cogs ledger was refused with % / %', sqlerrm, v_detail;
        end if;
      end;
      begin
        perform public.report_trial_balance(v_c, '{}'::jsonb);
        raise exception 'upgrade: the trial balance was served to the restricted accountant';
      exception when sqlstate 'P0001' then
        get stacked diagnostics v_detail = pg_exception_detail;
        if sqlerrm <> 'INSUFFICIENT_PERMISSION' or v_detail is distinct from '{"code": "cost_restricted"}' then
          raise exception 'upgrade: the trial balance was refused with % / %', sqlerrm, v_detail;
        end if;
      end;
      -- opening balances (R21): the restricted accountant is refused a row on a cost-sensitive account; goods in transit is no opening
      -- row for the owner either
      perform set_config('request.jwt.claims', jsonb_build_object('sub', v_u::text, 'role', 'authenticated')::text, true);
      set local role authenticated;
      begin
        perform public.opening_balances_validate(v_c, jsonb_build_array(jsonb_build_object('account_code', '5111', 'debit', 5)));
        raise exception 'upgrade: an opening row on 5111 was accepted for the restricted accountant';
      exception when sqlstate 'P0001' then
        get stacked diagnostics v_detail = pg_exception_detail;
        if sqlerrm <> 'INSUFFICIENT_PERMISSION' or v_detail is distinct from '{"code": "cost_restricted"}' then
          raise exception 'upgrade: the opening row was refused with % / %', sqlerrm, v_detail;
        end if;
      end;
      reset role;
      perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
      set local role authenticated;
      if (public.opening_balances_validate(v_c, jsonb_build_array(jsonb_build_object('account_code', '1142', 'debit', 5))) -> 'errors') is distinct from
         '[{"row": 1, "field": "account", "code": "system_account"}]'::jsonb then
        raise exception 'upgrade: an opening row on 1142 was not refused as system_account';
      end if;
      if (select count(*) from public.journal_entries where company_id = v_c and source_type = 'upgrade_cc') <> 2 then
        raise exception 'upgrade: the owner does not read both probe entries';
      end if;
      reset role;
      j := public.report_trial_balance(v_c, '{}'::jsonb);
      if j is null then raise exception 'upgrade: the owner''s trial balance failed'; end if;
      raise exception using errcode = 'P9997', message = 'rollback the cost probe';
    end;
  exception when sqlstate 'P9997' then
    null;
  end;
  perform set_config('request.jwt.claims', '', true);
  if exists (select 1 from public.journal_entries where source_type = 'upgrade_cc') then
    raise exception 'upgrade: the cost probe left rows behind';
  end if;

  -- T003 Task 5: stock transfers need the company's transit warehouse (one per company since T001); the migration creates nothing for old data
  if exists (select 1 from public.companies c where not exists (select 1 from public.warehouses w where w.company_id = c.id and w.kind = 'transit')) then
    raise exception 'upgrade: a company has no transit warehouse';
  end if;
  if (select count(*) from public.stock_transfers) <> 0 then
    raise exception 'upgrade: stock_transfers should be empty after an upgrade (nothing is backfilled)';
  end if;

  -- T003 Task AP: the approval functions after the upgrade of a production-shaped database: exactly these, no stale overload
  if (select string_agg(p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ' | ' order by p.proname)
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname in ('public', 'private') and p.proname in ('approval_request', 'approval_request_v2', 'verify_approval'))
     is distinct from 'approval_request(p_company_id uuid, p_approver_member_id uuid, p_pin text, p_permission text) | approval_request_v2(p_company_id uuid, p_approver_member_id uuid, p_pin text, p_permission text, p_context jsonb) | verify_approval(p_company uuid, p_approval jsonb, p_perm text, p_context jsonb)' then
    raise exception 'upgrade: the approval functions are not exactly approval_request (4 args), approval_request_v2 (5 args), verify_approval (4 args): %',
      (select string_agg(n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ' | ')
         from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.proname in ('approval_request', 'approval_request_v2', 'verify_approval'));
  end if;
  if (select p.pronargdefaults from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'verify_approval') <> 1 then
    raise exception 'upgrade: verify_approval.p_context must be optional';
  end if;
  if (select md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'approval_request')
     <> '295c46577c5932c477e51d9ae1635318' then
    raise exception 'upgrade: public.approval_request changed (the live function must stay as T001 shipped it)';
  end if;
  if not has_function_privilege('authenticated', 'public.approval_request(uuid, uuid, text, text)', 'execute')
     or not has_function_privilege('authenticated', 'public.approval_request_v2(uuid, uuid, text, text, jsonb)', 'execute')
     or has_function_privilege('anon', 'public.approval_request_v2(uuid, uuid, text, text, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'private.verify_approval(uuid, jsonb, text, jsonb)', 'execute') then
    raise exception 'upgrade: approval function grants are wrong';
  end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'private' and table_name = 'approval_tokens' and column_name = 'context') then
    raise exception 'upgrade: approval_tokens has no context column';
  end if;

  -- T003 Task 6: stock counts need inventory.count / inventory.count.post, granted since T001 (owner and branch_manager both, storekeeper the first);
  -- the migration creates nothing for old data (no BACKFILL)
  if exists (select 1 from (values ('owner', 'inventory.count'), ('owner', 'inventory.count.post'), ('branch_manager', 'inventory.count'),
                                   ('branch_manager', 'inventory.count.post'), ('storekeeper', 'inventory.count')) v(r, p)
              where not exists (select 1 from public.role_permissions rp where rp.role_code = v.r and rp.permission = v.p)) then
    raise exception 'upgrade: a stock-count permission is missing from the role matrix';
  end if;
  if exists (select 1 from public.role_permissions rp where rp.role_code = 'storekeeper' and rp.permission = 'inventory.count.post') then
    raise exception 'upgrade: a storekeeper must not hold inventory.count.post';
  end if;
  if (select count(*) from public.stock_counts) + (select count(*) from public.stock_count_lines) + (select count(*) from public.stock_count_record_requests) + (select count(*) from public.stock_count_open_items) <> 0 then
    raise exception 'upgrade: the count tables should be empty after an upgrade (nothing is backfilled)';
  end if;

  -- T003 Task 7 (owner redesign): a write-off is drafted with inventory.transfer (owner, branch_manager and storekeeper hold it, granted since T001 /
  -- Task 5) and approved with inventory.adjust (owner and branch_manager, NOT the storekeeper); the migration creates nothing for old data (no BACKFILL)
  if exists (select 1 from (values ('owner', 'inventory.adjust'), ('branch_manager', 'inventory.adjust'), ('owner', 'inventory.transfer'),
                                   ('branch_manager', 'inventory.transfer'), ('storekeeper', 'inventory.transfer')) v(r, p)
              where not exists (select 1 from public.role_permissions rp where rp.role_code = v.r and rp.permission = v.p)) then
    raise exception 'upgrade: inventory.adjust / inventory.transfer is missing from the role matrix';
  end if;
  if exists (select 1 from public.role_permissions rp where rp.role_code = 'storekeeper' and rp.permission = 'inventory.adjust') then
    raise exception 'upgrade: a storekeeper must not hold inventory.adjust';
  end if;
  if (select count(*) from public.stock_adjustments) + (select count(*) from public.stock_adjustment_lines) + (select count(*) from public.stock_adjustment_line_costs) <> 0 then
    raise exception 'upgrade: the write-off tables should be empty after an upgrade (nothing is backfilled)';
  end if;

  -- T003 Task 9c (O22, BACKFILL T003-12): the seeded continuous units allow fractions, piece and carton do not (the company has no stored
  -- quantity, so no other unit is switched on); the backfill writes one audited update per switched unit
  if (select string_agg(name_ar || '=' || allows_fractions::text, ',' order by name_ar) from public.units where company_id = v_c)
     is distinct from 'جرام=true,حبة=false,كرتونة=false,كيلو=true,لتر=true' then
    raise exception 'upgrade: units.allows_fractions after the backfill: %',
      (select string_agg(name_ar || '=' || allows_fractions::text, ',' order by name_ar) from public.units where company_id = v_c);
  end if;
  if (select count(*) from audit.log where company_id = v_c and table_name = 'units' and action = 'update') <> 3 then
    raise exception 'upgrade: the allows_fractions backfill should be 3 audited unit updates';
  end if;

  -- T004 Task 1 (BACKFILL T004-1): the company got one cash customer «عميل نقدي» on its default price list, open to every branch, SDG, no limit;
  -- the insert is audited without a user; and the customer RPCs work on the upgraded company
  if (select count(*) from public.customers where company_id = v_c) <> 1
     or not exists (select 1 from public.customers where company_id = v_c and is_cash_customer and name = 'عميل نقدي' and code = 'CASH'
                       and all_branches and is_active and currency = 'SDG' and credit_limit is null
                       and price_list_id = (select id from public.price_lists where company_id = v_c and is_default)) then
    raise exception 'upgrade: expected exactly one cash customer after the T004-1 backfill';
  end if;
  if (select count(*) from audit.log where company_id = v_c and table_name = 'customers' and action = 'insert' and user_id is null) <> 1 then
    raise exception 'upgrade: the cash customer insert should be one audited row without a user';
  end if;
  -- M5 (BACKFILL M5-TYPE): the cash customer is an individual; the backfill wrote no audit row (the trigger is off around it)
  if (select customer_type from public.customers where company_id = v_c and is_cash_customer) is distinct from 'individual' then
    raise exception 'upgrade: the cash customer should be an individual after the M5-TYPE backfill';
  end if;
  if exists (select 1 from audit.log where company_id = v_c and table_name = 'customers' and action = 'update') then
    raise exception 'upgrade: the M5-TYPE backfill should write no audit row';
  end if;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_owner::text, 'role', 'authenticated')::text, true);
  j := public.customer_statement(v_c, (select id from public.customers where company_id = v_c and is_cash_customer), null, null);
  if j ->> 'closing_balance' is distinct from '0' then
    raise exception 'upgrade: the cash customer statement should be empty, got %', j;
  end if;
  perform set_config('request.jwt.claims', '', true);

  -- SV-a (BACKFILL SV-1): the company got its six stock voucher reasons (3 issue, 3 receipt, all active), the four with an obviously right account mapped
  -- to a usable account (5113, 5311 and 5114 twice), and the permissions of the vouchers exist for the storekeeper
  if (select count(*) from public.stock_voucher_reasons where company_id = v_c) <> 6
     or (select count(*) from public.stock_voucher_reasons where company_id = v_c and direction = 'issue') <> 3
     or (select count(*) from public.stock_voucher_reasons where company_id = v_c and is_active) <> 6 then
    raise exception 'upgrade: expected six active stock voucher reasons (three issue, three receipt) after the SV-1 backfill';
  end if;
  if (select string_agg(vr.direction || ':' || a.code, ',' order by vr.direction, a.code) from public.stock_voucher_reasons vr
        join public.accounts a on a.id = vr.account_id and a.company_id = vr.company_id where vr.company_id = v_c and a.is_active and not a.is_group)
     is distinct from 'issue:5113,issue:5311,receipt:5114,receipt:5114' then
    raise exception 'upgrade: the seeded stock voucher reasons are not mapped as expected';
  end if;
  if not exists (select 1 from public.role_permissions where role_code = 'storekeeper' and permission = 'inventory.voucher.post') then
    raise exception 'upgrade: the storekeeper should hold inventory.voucher.post';
  end if;

  -- O30 (BACKFILL WH-1): every branch with an active normal warehouse has exactly one default sales warehouse
  if exists (select 1 from public.branches b
              where exists (select 1 from public.warehouses x where x.branch_id = b.id and x.kind = 'normal' and x.is_active)
                and (select count(*) from public.warehouses d where d.branch_id = b.id and d.is_default_sales) <> 1) then
    raise exception 'upgrade: every branch with an active normal warehouse must have exactly one default sales warehouse';
  end if;

  -- O32: every posted write-off, sent transfer and received transfer carries its business date (the migration backfills the company-time date of the real timestamp)
  if exists (select 1 from public.stock_adjustments a where a.posted_at is not null and a.doc_date is null)
     or exists (select 1 from public.stock_transfers t where t.sent_at is not null and t.doc_date is null)
     or exists (select 1 from public.stock_transfers t where (t.received_at is null) <> (t.receive_date is null) or t.receive_date < t.doc_date)
     or exists (select 1 from public.stock_vouchers v where v.status = 'posted' and v.doc_date is null) then
    raise exception 'upgrade: a posted stock document has no document date';
  end if;

  -- T005 Task 7 (BACKFILL T005-7): the branch manager records attendance; the company got hr_settings (divisor 30, present by default), the three
  -- leave types and the five pay components of the template on its own chart (rate 0)
  if not exists (select 1 from public.role_permissions where role_code = 'branch_manager' and permission = 'hr.attendance.manage') then
    raise exception 'upgrade: the branch manager should hold hr.attendance.manage';
  end if;
  if (select count(*) from public.hr_settings s where s.company_id = v_c and s.absence_divisor = 30 and s.default_present) <> 1 then
    raise exception 'upgrade: expected one hr_settings row (divisor 30, present by default) after the T005-7 backfill';
  end if;
  if (select string_agg(code, ',' order by code collate "C") from public.leave_types where company_id = v_c) is distinct from 'ANNUAL,SICK,UNPAID' then
    raise exception 'upgrade: expected the three leave types after the T005-7 backfill';
  end if;
  if (select string_agg(p.code || ':' || coalesce(x.code, '-') || '/' || coalesce(y.code, '-') || ':' || p.rate::numeric(5,1), ',' order by p.code collate "C")
        from public.pay_components p
        left join public.accounts x on x.id = p.expense_account_id
        left join public.accounts y on y.id = p.liability_account_id
       where p.company_id = v_c)
     is distinct from 'HOUSING:5212/-:0.0,INCOME_TAX:-/2133:0.0,SI_EMPLOYEE:-/2125:0.0,SI_EMPLOYER:5213/2125:0.0,TRANSPORT:5212/-:0.0' then
    raise exception 'upgrade: the pay component template is not mapped as expected after the T005-7 backfill';
  end if;

  -- T009 (BACKFILL T9A-CAT): every company got the three first categories of its customers and of its suppliers
  if exists (select 1 from public.companies c
              where (select count(*) from public.party_categories p where p.company_id = c.id and p.kind = 'customer') <> 3
                 or (select count(*) from public.party_categories p where p.company_id = c.id and p.kind = 'supplier') <> 3) then
    raise exception 'upgrade: a company has no first party categories after the T9A-CAT backfill';
  end if;

  -- T012 (20270126000001): the goods sold and not delivered. The wholesale company had accounts of its own under 1143 and 1144 (remap-before-ca / -cc):
  -- they are as they were, and ours took 1145; the others got 1143
  if (select string_agg(c.activity_type || ':' || a.code || ':' || a.normal_balance || ':' || p.code, ',' order by c.activity_type) from public.accounts a
        join public.companies c on c.id = a.company_id join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id
        join public.account_mappings m on m.company_id = a.company_id and m.account_id = a.id and m.key = a.system_key and m.branch_id is null
       where a.system_key = 'inventory_undelivered' and a.company_id in (v_c, v_w, v_s))
       is distinct from 'other:1143:credit:114,supermarket:1143:credit:114,wholesale:1145:credit:114'
     or (select string_agg(a.code || a.name_ar, ',' order by a.code) from public.accounts a where a.company_id = v_w and a.code in ('1143', '1144'))
       is distinct from '1143مخزن مخصص,1144بضاعة في الطريق مخصص' then
    raise exception 'upgrade: the account of the goods sold and not delivered';
  end if;
  -- T013 (20270131000001): the purchases on the way: the first free code from 1144, after the wholesale company's own 1143 and 1144 and T012's 1145
  if (select string_agg(c.activity_type || ':' || a.code || ':' || a.normal_balance || ':' || p.code, ',' order by c.activity_type) from public.accounts a
        join public.companies c on c.id = a.company_id join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id
        join public.account_mappings m on m.company_id = a.company_id and m.account_id = a.id and m.key = a.system_key and m.branch_id is null
       where a.system_key = 'purchases_in_transit' and a.company_id in (v_c, v_w, v_s))
       is distinct from 'other:1144:debit:114,supermarket:1144:debit:114,wholesale:1146:debit:114' then
    raise exception 'upgrade: the account of the purchases on the way';
  end if;
  -- T013 (20270202000001): the claims on suppliers: nobody had an account of their own there
  if (select string_agg(c.activity_type || ':' || a.code || ':' || a.normal_balance || ':' || p.code, ',' order by c.activity_type) from public.accounts a
        join public.companies c on c.id = a.company_id join public.accounts p on p.company_id = a.company_id and p.id = a.parent_id
        join public.account_mappings m on m.company_id = a.company_id and m.account_id = a.id and m.key = a.system_key and m.branch_id is null
       where a.system_key = 'supplier_claims' and a.company_id in (v_c, v_w, v_s))
       is distinct from 'other:1156:debit:115,supermarket:1156:debit:115,wholesale:1156:debit:115' then
    raise exception 'upgrade: the account of the claims on suppliers';
  end if;

  raise notice 'upgrade checks passed for company %', v_c;
end $$;

-- fingerprint of everything the backfill writes (compared by the job before and after a second run)
-- T010 (20270124000001): the invitation that was open before the release has its record, its link opens the page and joins. Undone at the end.
do $$
declare
  v_tok constant text := repeat('u', 43);
  v_u uuid := gen_random_uuid();
  v_s uuid := gen_random_uuid();
  v jsonb;
begin
  if (select count(*) from private.member_invite_tokens where token_hash = encode(extensions.digest(v_tok, 'sha256'), 'hex') and result = 'open') <> 1 then
    raise exception 'upgrade: the open invitation has no record of its link';
  end if;
  begin
    insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at, created_at, updated_at)
    values (v_u, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'invited@upgrade.test', now(), now(), now());
    insert into auth.sessions (id, user_id, created_at, updated_at) values (v_s, v_u, now(), now());
    update auth.users set encrypted_password = '$2a$10$chosen after the code' where id = v_u;
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_u::text, 'role', 'authenticated', 'session_id', v_s,
      'amr', jsonb_build_array(jsonb_build_object('method', 'otp', 'timestamp', floor(extract(epoch from now())))))::text, true);
    v := public.member_invite_preview(v_tok);
    if v ->> 'state' <> 'open' or v ->> 'viewer' <> 'invited' or v ->> 'inviter_name' <> 'owner@upgrade.test' then
      raise exception 'upgrade: the open invitation reads %', v;
    end if;
    if not (public.member_accept_invite(v_tok)) ? 'company_id' then
      raise exception 'upgrade: the open invitation does not join';
    end if;
    raise exception using errcode = 'MZ001', message = 'undo';
  exception when sqlstate 'MZ001' then null;
  end;
end $$;

select md5(coalesce((select string_agg(id::text || code || coalesce(parent_id::text, '') || name_ar || is_control::text || is_cost_sensitive::text, ',' order by id)
                       from public.accounts), '')
           || coalesce((select string_agg(id::text || coalesce(branch_id::text, '') || key || account_id::text, ',' order by id)
                          from public.account_mappings), '')
           || coalesce((select string_agg(id::text || branch_id::text || account_id::text || name, ',' order by id)
                          from public.cash_accounts), '')
           || coalesce((select string_agg(id::text || rate::text, ',' order by id) from public.exchange_rates), '')
           || coalesce((select string_agg(id::text || name_ar || is_default::text || is_active::text, ',' order by id)
                          from public.price_lists), '')
           || coalesce((select string_agg(id::text || name_ar || company_id::text || allows_fractions::text, ',' order by id) from public.units), '')
           || coalesce((select string_agg(id::text || code || name || is_cash_customer::text || coalesce(price_list_id::text, '') || customer_type, ',' order by id)
                          from public.customers), '')
           || coalesce((select string_agg(id::text || is_default_sales::text, ',' order by id) from public.warehouses), '')
           || coalesce((select string_agg(id::text || direction || name_ar || coalesce(account_id::text, '') || is_active::text, ',' order by id)
                          from public.stock_voucher_reasons), '')
           || coalesce((select string_agg(id::text || settings::text, ',' order by id) from public.companies), '')
           || coalesce((select string_agg(company_id::text || absence_divisor || late_rule::text || overtime_rate || default_present, ',' order by company_id)
                          from public.hr_settings), '')
           || coalesce((select string_agg(id::text || code || coalesce(annual_days::text, '') || paid::text || is_active::text, ',' order by id)
                          from public.leave_types), '')
           || coalesce((select string_agg(id::text || code || kind || calc || rate::text || coalesce(expense_account_id::text, '')
                                          || coalesce(liability_account_id::text, ''), ',' order by id) from public.pay_components), '')
           || coalesce((select string_agg(id::text || kind || name_ar || is_active::text, ',' order by id) from public.party_categories), '')
           || coalesce((select string_agg(role_code || permission, ',' order by role_code, permission) from public.role_permissions), '')
           || (select count(*)::text from audit.log)) as fingerprint;
