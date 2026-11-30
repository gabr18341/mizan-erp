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

  -- 25 system keys once each, 25 company-level mappings each on its own system account
  select count(*), count(distinct system_key) into v_n, v_m from public.accounts where company_id = v_c and system_key is not null;
  if v_n <> 25 or v_m <> 25 then
    raise exception 'upgrade: % system accounts / % distinct keys (expected 25)', v_n, v_m;
  end if;
  select count(*) into v_n from public.account_mappings m
    join public.accounts a on a.company_id = m.company_id and a.id = m.account_id and a.system_key = m.key
   where m.company_id = v_c and m.branch_id is null;
  if v_n <> 25 or (select count(*) from public.account_mappings where company_id = v_c and branch_id is null) <> 25 then
    raise exception 'upgrade: % company-level mappings on their system accounts (expected 25)', v_n;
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

  raise notice 'upgrade checks passed for company %', v_c;
end $$;

-- fingerprint of everything the backfill writes (compared by the job before and after a second run)
select md5(coalesce((select string_agg(id::text || code || coalesce(parent_id::text, '') || name_ar, ',' order by id)
                       from public.accounts), '')
           || coalesce((select string_agg(id::text || coalesce(branch_id::text, '') || key || account_id::text, ',' order by id)
                          from public.account_mappings), '')
           || coalesce((select string_agg(id::text || branch_id::text || account_id::text || name, ',' order by id)
                          from public.cash_accounts), '')
           || coalesce((select string_agg(id::text || rate::text, ',' order by id) from public.exchange_rates), '')
           || (select count(*)::text from audit.log)) as fingerprint;
