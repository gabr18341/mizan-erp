-- T002 final review C1: accounting setup for companies created before T002 (the production database holds T001
-- companies). 20261215000002 already gave them a fiscal year (12 open months of the current year); this migration gives
-- every company that has NO account yet what onboarding_create_company gives a new one (20261215000005), so every
-- accounting RPC and branch_upsert work for it:
--  1. the chart of its activity ('other' -> supermarket), copied from private.coa_templates exactly as onboarding does
--     (same columns, normal_balance included; created_by null: no user did it);
--  2. one company-level mapping per system key (25);
--  3. the main branch's SDG box on 1111 (key cash): the branch onboarding recorded in private.onboarding_requests, else the
--     company's earliest-created branch;
--  4. every other branch, active or not, in created_at order: a box «خزينة <branch>» through private.create_cash_account
--     with its branch-level 'cash' mapping, exactly as branch_upsert does (advisory lock, audited inserts);
--  5. the USD rate onboarding kept in companies.settings->'onboarding_usd_rate' (a positive number) as the first
--     exchange_rates row, effective at the company's creation, unless the company already has a USD rate.
-- Idempotent: a company that already has an account is skipped as a whole, so a second run changes nothing.
-- Runs without a request: auth.uid() and the audit context settings are null here, which private.audit_trigger (the
-- only trigger these inserts fire: accounts, account_mappings, cash_accounts, exchange_rates) records as null.
do $$
declare
  r record;
  b record;
  v_tmpl text;
  v_main uuid;
  v_rate numeric;
begin
  for r in
    select c.id, c.activity_type, c.settings, c.created_at
      from public.companies c
     where not exists (select 1 from public.accounts a where a.company_id = c.id)
     order by c.created_at, c.id
  loop
    v_tmpl := case when r.activity_type = 'wholesale' then 'wholesale' else 'supermarket' end;

    -- 1. chart
    with t as (
      select tc.code, tc.parent_code, tc.name_ar, tc.name_en, tc.type, tc.is_group, tc.normal_balance, tc.system_key,
             gen_random_uuid() as id
        from private.coa_templates tc
       where tc.activity_type = v_tmpl)
    insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, created_by)
    select t.id, r.id, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, null
      from t left join t p on p.code = t.parent_code;

    -- 2. company-level mappings
    insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
    select a.company_id, null, a.system_key, a.id, null
      from public.accounts a
     where a.company_id = r.id and a.system_key is not null;

    -- 3. the main branch's box (1111)
    v_main := null;
    select o.branch_id into v_main
      from private.onboarding_requests o
      join public.branches br on br.company_id = o.company_id and br.id = o.branch_id
     where o.company_id = r.id
     order by o.created_at
     limit 1;
    if v_main is null then
      select br.id into v_main from public.branches br where br.company_id = r.id order by br.created_at, br.id limit 1;
    end if;
    if v_main is not null then
      insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency, created_by)
      select r.id, v_main, a.id, 'cash', a.name_ar, 'SDG', null
        from public.accounts a where a.company_id = r.id and a.system_key = 'cash';
    end if;

    -- 4. a box for every other branch
    for b in
      select br.id, br.name_ar, br.name_en
        from public.branches br
       where br.company_id = r.id and br.id is distinct from v_main
       order by br.created_at, br.id
    loop
      perform private.create_cash_account(r.id, b.id, 'cash', 'SDG', left('خزينة ' || b.name_ar, 120),
                                          left('Cash Box – ' || coalesce(b.name_en, b.name_ar), 120), true);
    end loop;

    -- 5. the onboarding USD rate
    v_rate := null;
    if jsonb_typeof(r.settings -> 'onboarding_usd_rate') = 'number' then
      v_rate := (r.settings ->> 'onboarding_usd_rate')::numeric;
    end if;
    if v_rate > 0 and v_rate < 1000000000000
       and not exists (select 1 from public.exchange_rates x where x.company_id = r.id and x.currency = 'USD') then
      insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
      values (r.id, 'USD', round(v_rate, 8), r.created_at, null);
    end if;
  end loop;
end $$;
