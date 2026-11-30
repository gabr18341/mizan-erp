-- T002 Task 7: the accounting reports (PRD 07 §7, PRD 02, TRD 03 §10, database.md §2).
-- Adds seven read RPCs returning jsonb: report_trial_balance, report_general_ledger, report_income_statement,
-- report_balance_sheet, report_cash_movement, report_tax, report_fx_differences, and three private helpers:
--   private.report_args       parses and validates p_filters and intersects the requested branches with the caller's scope
--   private.report_ledger     the one set-based aggregation over journal_lines (per account, optionally per branch)
--   private.report_statement  trial balance / income statement / balance sheet: the chart tree with group subtotals
-- Decisions (controller amendments A-H of Task 7):
--  A. The branch of a figure is journal_lines.branch_id. branch_ids filters lines; omitted = every branch in the caller's
--     scope. by_branch = true (trial balance, income statement, balance sheet) adds branches:[{branch_id, branch_name,
--     rows, totals}] next to the consolidated rows / totals.
--  B. branch_ids is intersected with the caller's scope (company_members.all_branches / member_branches); a branch outside
--     it is silently dropped, so a caller never sees a figure of a branch he cannot access, nor a total that includes one.
--  C. Rows are the chart tree in code order with group subtotals (rolled up by code prefix; the chart obeys code = parent
--     code + one digit). debit / credit are the movement of the window; balance is signed to the account's SECTION
--     (asset / expense: debit - credit; liability / equity / revenue: credit - debit), so a contra account is negative inside
--     its section. level limits the depth (code length). Accounts without any line up to `to` are not listed.
--  D. Balance sheet equity carries a computed amount on 3213 (current_year_earnings) = net income of every revenue and
--     expense line up to as_of (closing entries zero the closed years and put their result in 3212, so nothing is counted
--     twice; years not yet closed are included, so assets = liabilities + equity always).
--  E. 25 system keys (interbranch added by Task 7b), no fx_diff: report_fx_differences reports fx_gain / fx_loss and their net; report_tax reports output
--     (tax_output key / mapping and taxes.account_out) and input (tax_input and taxes.account_in) and the net payable;
--     report_cash_movement lists every cash_accounts box (cash and bank): opening, in, out, closing.
--  F. Trial balance and balance sheet carry warnings:[{code:'OPENING_NOT_ZERO', balance, side}] (same shape as Task 6)
--     when 3214 (opening_balance) is not zero at the report date over the caller's scope.
--  G. Only journal_lines are read (drafts keep their lines as jsonb); an original and its reversal net out. The income
--     statement leaves out year_close entries, otherwise a closed year would show a zero result.
--  H. Permission: reports.profit.view for all seven (TRD 03 §10 names no narrower one for the accounting reports). Each RPC
--     authorizes first and carries `set statement_timeout = '15s'` in its SET clause (TRD 07 §1). Postgres itself does not
--     bound the running statement with a function's statement_timeout (the timer is armed when the calling statement
--     starts); the limit is effective because PostgREST reads the called function's SET settings and applies them to the
--     request transaction before it runs the call ("hoisting" of function settings). A direct SQL caller is not bounded by
--     it, and a set_config inside the body would not help either. They are VOLATILE on purpose:
--     rule 'rpc:report_*' is a user-keyed rate limit and invariant 13 forbids STABLE for such RPCs (PostgREST would run a
--     STABLE function in a read-only transaction where the limiter cannot count).
--  I. Task 7b (owner decision 2026-11-30), account 1155 (key interbranch), whose lines the engine adds so that every
--     branch nets to zero inside every entry:
--     * consolidated (the caller's effective branch set is EVERY branch of the company): trial balance and balance sheet
--       leave 1155 out of rows and totals; if its company-wide balance at the report date is not zero they add
--       warnings:[{code:'INTERBRANCH_NOT_ZERO', balance, side}] and report `balanced` as the totals then stand;
--     * per branch (by_branch blocks, and any result whose branch set is not the whole company): on the balance sheet a
--       debit balance stays under assets (group 115); a credit balance leaves assets and becomes a positive row
--       {code:'1155', name_ar, name_en, type:'liability', reclassified:true} closing current liabilities (group 21),
--       counted in groups 21 / 2 and in totals.liabilities. The trial balance keeps the natural debit / credit columns;
--     * report_general_ledger rows carry counterparty_branch_id; report_interbranch reconciles the branches.
-- p_filters {from?, to?, as_of? (balance sheet), branch_ids?, level?, by_branch?, account_id? / limit? / after? (general ledger)}; dates are
-- 'YYYY-MM-DD'. `to` defaults to today (company time zone) and `from` to the start of the fiscal year containing `to`;
-- as_of defaults to `to`. Bad input => VALIDATION_FAILED {errors:[{field, code}]}.

-- ================================================================ private.report_args
create or replace function private.report_args(p_company uuid, p_member uuid, p_filters jsonb, p_kind text)
returns table (o_from date, o_to date, o_branches uuid[], o_level int, o_by_branch boolean, o_account uuid,
               o_limit int, o_after_date date, o_after_no text, o_after_line int)
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_field text := 'filters';
  v_from date;
  v_to date;
  v_as_of date;
  v_level int;
  v_by boolean := false;
  v_acc uuid;
  v_limit int := 200;
  v_ad date;
  v_an text;
  v_al int;
  v_req uuid[];
  v_scope uuid[];
  v_today date;
begin
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company;

  begin
    if jsonb_typeof(v_f) <> 'object' then
      raise exception 'x';
    end if;
    v_field := 'from';
    if v_f ? 'from' and jsonb_typeof(v_f -> 'from') <> 'null' then
      if jsonb_typeof(v_f -> 'from') <> 'string' or (v_f ->> 'from') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_from := (v_f ->> 'from')::date;
    end if;
    v_field := 'to';
    if v_f ? 'to' and jsonb_typeof(v_f -> 'to') <> 'null' then
      if jsonb_typeof(v_f -> 'to') <> 'string' or (v_f ->> 'to') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_to := (v_f ->> 'to')::date;
    end if;
    v_field := 'as_of';
    if v_f ? 'as_of' and jsonb_typeof(v_f -> 'as_of') <> 'null' then
      if jsonb_typeof(v_f -> 'as_of') <> 'string' or (v_f ->> 'as_of') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_as_of := (v_f ->> 'as_of')::date;
    end if;
    v_field := 'level';
    if v_f ? 'level' and jsonb_typeof(v_f -> 'level') <> 'null' then
      if jsonb_typeof(v_f -> 'level') <> 'number' or (v_f ->> 'level')::numeric <> trunc((v_f ->> 'level')::numeric)
         or (v_f ->> 'level')::numeric < 1 or (v_f ->> 'level')::numeric > 20 then
        raise exception 'x';
      end if;
      v_level := (v_f ->> 'level')::int;
    end if;
    v_field := 'by_branch';
    if v_f ? 'by_branch' and jsonb_typeof(v_f -> 'by_branch') <> 'null' then
      if jsonb_typeof(v_f -> 'by_branch') <> 'boolean' then
        raise exception 'x';
      end if;
      v_by := (v_f ->> 'by_branch')::boolean;
    end if;
    v_field := 'account_id';
    if v_f ? 'account_id' and jsonb_typeof(v_f -> 'account_id') <> 'null' then
      if jsonb_typeof(v_f -> 'account_id') <> 'string' then
        raise exception 'x';
      end if;
      v_acc := (v_f ->> 'account_id')::uuid;
    end if;
    v_field := 'limit';
    if v_f ? 'limit' and jsonb_typeof(v_f -> 'limit') <> 'null' then
      if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
         or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 500 then
        raise exception 'x';
      end if;
      v_limit := (v_f ->> 'limit')::int;
    end if;
    v_field := 'after';
    if v_f ? 'after' and jsonb_typeof(v_f -> 'after') <> 'null' then
      if jsonb_typeof(v_f -> 'after') <> 'object' or coalesce(jsonb_typeof(v_f -> 'after' -> 'entry_date'), 'null') <> 'string'
         or (v_f -> 'after' ->> 'entry_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
         or coalesce(jsonb_typeof(v_f -> 'after' -> 'number'), 'null') <> 'string'
         or coalesce(jsonb_typeof(v_f -> 'after' -> 'line_no'), 'null') <> 'number'
         or (v_f -> 'after' ->> 'line_no')::numeric <> trunc((v_f -> 'after' ->> 'line_no')::numeric)
         or (v_f -> 'after' ->> 'line_no')::numeric < 1 then
        raise exception 'x';
      end if;
      v_ad := (v_f -> 'after' ->> 'entry_date')::date;
      v_an := v_f -> 'after' ->> 'number';
      v_al := (v_f -> 'after' ->> 'line_no')::int;
    end if;
    v_field := 'branch_ids';
    if v_f ? 'branch_ids' and jsonb_typeof(v_f -> 'branch_ids') <> 'null' then
      if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500 then
        raise exception 'x';
      end if;
      if exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string') then
        raise exception 'x';
      end if;
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', v_field, 'code', 'invalid')))::text;
  end;

  if p_kind = 'bs' then
    v_to := coalesce(v_as_of, v_to, v_today);
    v_from := null;
  else
    v_to := coalesce(v_to, v_today);
    if v_from is null then
      select f.start_date into v_from from public.fiscal_years f
       where f.company_id = p_company and v_to between f.start_date and f.end_date;
      v_from := coalesce(v_from, make_date(extract(year from v_to)::int, 1, 1));
    end if;
    if v_from > v_to then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'from', 'code', 'after_to')))::text;
    end if;
  end if;

  -- the caller's branches of this company, then the requested ones inside them
  select coalesce(array_agg(b.id order by b.code), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = p_member and m.company_id = p_company
   where b.company_id = p_company
     and (m.all_branches
          or exists (select 1 from public.member_branches mb
                      where mb.company_id = p_company and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;

  return query select v_from, v_to, v_scope, v_level, v_by, v_acc, v_limit, v_ad, v_an, v_al;
end $$;

-- ================================================================ private.report_ledger
-- Per account (and per branch when p_by_branch) sums of journal_lines of the given branches up to p_to:
--   open_*  lines before p_from (only when p_with_open; otherwise the scan starts at p_from),
--   mov_*   lines from p_from to p_to.
-- p_accounts / p_types narrow the accounts; p_ex_close leaves out year_close entries.
-- Uses journal_lines_branch_date_idx (company, branch, date) or, with p_accounts, journal_lines_account_date_idx.
create or replace function private.report_ledger(
  p_company uuid, p_branches uuid[], p_from date, p_to date, p_by_branch boolean,
  p_accounts uuid[], p_types text[], p_with_open boolean, p_ex_close boolean)
returns table (a_id uuid, br_id uuid, open_dr numeric, open_cr numeric, mov_dr numeric, mov_cr numeric,
               cur_open numeric, cur_in numeric, cur_out numeric)
language plpgsql security definer set search_path = ''
as $$
begin
  return query
  select l.account_id,
         case when p_by_branch then l.branch_id end,
         coalesce(sum(l.debit) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= p_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= p_from), 0),
         -- the same in the line currency (amount_currency is positive; the side says the sign): only meaningful for a
         -- non-SDG account, where every line is in that currency
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end) filter (where l.entry_date < p_from), 0),
         coalesce(sum(l.amount_currency) filter (where l.debit > 0 and l.entry_date >= p_from), 0),
         coalesce(sum(l.amount_currency) filter (where l.credit > 0 and l.entry_date >= p_from), 0)
    from public.journal_lines l
    join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
   where l.company_id = p_company
     and l.branch_id = any (p_branches)
     and l.entry_date <= p_to
     and (p_with_open or l.entry_date >= p_from)
     and (p_accounts is null or l.account_id = any (p_accounts))
     and (p_types is null or a.type = any (p_types))
     and (not p_ex_close or not exists (select 1 from public.journal_entries e
                                         where e.company_id = l.company_id and e.id = l.entry_id
                                           and e.source_type = 'year_close'))
   group by l.account_id, 2;
end $$;

-- ================================================================ private.report_statement
-- p_kind: 'tb' trial balance (all accounts, opening + window movement + closing), 'is' income statement (revenue and
-- expense, window movement), 'bs' balance sheet (asset / liability / equity cumulative to p_to, p_from unused).
-- Returns {rows, totals, warnings, from/to | as_of [, branches]}; see the report RPCs for the shapes.
create or replace function private.report_statement(
  p_company uuid, p_kind text, p_branches uuid[], p_from date, p_to date, p_level int, p_by_branch boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_res jsonb;
  v_ib uuid;          -- 1155, the interbranch account (I)
  v_all boolean;      -- the branch set is every branch of the company: the consolidated presentation applies
begin
  select a.id into v_ib from public.accounts a where a.company_id = p_company and a.system_key = 'interbranch';
  select count(*) = cardinality(p_branches) into v_all
    from public.branches b where b.company_id = p_company;
  with
  led as (
    select * from private.report_ledger(p_company, p_branches,
             case when p_kind = 'bs' then '-infinity'::date else p_from end, p_to, p_by_branch, null,
             case when p_kind = 'is' then array['revenue', 'expense'] else null end,
             p_kind <> 'is', p_kind = 'is')),
  -- (dim, account): dim null = consolidated over the requested branches, else one branch
  leaf0 as (
    select null::uuid as dim, x.a_id, sum(x.open_dr) as od, sum(x.open_cr) as oc, sum(x.mov_dr) as md, sum(x.mov_cr) as mc
      from led x group by x.a_id
    union all
    select x.br_id, x.a_id, x.open_dr, x.open_cr, x.mov_dr, x.mov_cr from led x where p_by_branch),
  -- balance sheet: the result of the revenue and expense lines is a computed amount on 3213
  earn as (
    select z.dim, sum(z.mc - z.md) as e
      from leaf0 z
      join public.accounts a on a.company_id = p_company and a.id = z.a_id
     where p_kind = 'bs' and a.type in ('revenue', 'expense')
     group by z.dim),
  cye as (
    select a.id from public.accounts a where a.company_id = p_company and a.system_key = 'current_year_earnings'),
  leaf1 as (
    select u.dim, u.a_id, sum(u.od) as od, sum(u.oc) as oc, sum(u.md) as md, sum(u.mc) as mc, sum(u.cmp) as cmp
      from (select z.dim, z.a_id, z.od, z.oc, z.md, z.mc, 0::numeric as cmp from leaf0 z
            union all
            select e.dim, c.id, 0::numeric, 0::numeric, greatest(- e.e, 0), greatest(e.e, 0), e.e
              from earn e cross join cye c where e.e <> 0) u
     group by u.dim, u.a_id),
  acc as (
    select a.id, a.parent_id, a.code, a.name_ar, a.name_en, a.type, a.is_group, a.system_key,
           char_length(a.code) as lvl,
           case when a.type in ('asset', 'expense') then 1 else -1 end as sg
      from public.accounts a
     where a.company_id = p_company
       and (p_kind = 'tb'
            or (p_kind = 'is' and a.type in ('revenue', 'expense'))
            or (p_kind = 'bs' and a.type in ('asset', 'liability', 'equity')))
    union all
    -- (I) the reclassified 1155 of the balance sheet: a liability row under 21; code '21~' sorts after every 21x code
    -- (collate "C", codes are digits) and is shown as '1155'
    select a.id, g.id, '21~', a.name_ar, a.name_en, 'liability', false, a.system_key, char_length(a.code), -1
      from public.accounts a
      join public.accounts g on g.company_id = p_company and g.code = '21'
     where p_kind = 'bs' and a.company_id = p_company and a.id = v_ib),
  -- the leaves with the code they roll up under (I): 1155 leaves the consolidated statements, and a credit 1155 of a
  -- per-branch balance sheet rolls up under 21 as '21~'
  leaf2 as (
    select f.dim, f.a_id, f.od, f.oc, f.md, f.mc, f.cmp,
           case when p_kind = 'bs' and f.a_id = v_ib and f.od + f.md - f.oc - f.mc < 0 then '21~' else la.code end as vcode
      from leaf1 f
      join acc la on la.id = f.a_id and la.code <> '21~'
     where f.a_id is distinct from v_ib or f.dim is not null or not v_all),
  -- every account (group or leaf) = the sum of the leaves under its code
  roll as (
    select f.dim, a.id, a.parent_id, a.code, a.name_ar, a.name_en, a.type, a.is_group, a.system_key, a.lvl, a.sg,
           sum(f.od) as od, sum(f.oc) as oc, sum(f.md) as md, sum(f.mc) as mc, sum(f.cmp) as cmp,
           sum(greatest(f.od + f.md - f.oc - f.mc, 0)) as cd,
           sum(greatest(f.oc + f.mc - f.od - f.md, 0)) as cc
      from acc a
      join leaf2 f on starts_with(f.vcode, a.code)
     group by f.dim, a.id, a.parent_id, a.code, a.name_ar, a.name_en, a.type, a.is_group, a.system_key, a.lvl, a.sg
    having sum(f.od) <> 0 or sum(f.oc) <> 0 or sum(f.md) <> 0 or sum(f.mc) <> 0),
  -- (I) the company-wide balance of 1155 (consolidated only)
  ibx as (
    select coalesce(sum(z.od + z.md - z.oc - z.mc), 0) as b from leaf0 z where z.dim is null and z.a_id = v_ib),
  s as (
    select r.*, r.sg * (r.od - r.oc) as opening, r.sg * (r.od + r.md - r.oc - r.mc) as bal from roll r),
  rj as (
    select x.dim,
           jsonb_agg(jsonb_build_object(
             'account_id', x.id, 'parent_id', x.parent_id, 'code', case when x.code = '21~' then '1155' else x.code end,
             'name_ar', x.name_ar, 'name_en', x.name_en,
             'type', x.type, 'is_group', x.is_group, 'level', x.lvl, 'system_key', x.system_key,
             'opening', x.opening, 'debit', x.md, 'credit', x.mc, 'balance', x.bal,
             'closing_debit', x.cd, 'closing_credit', x.cc)
             || case when x.cmp <> 0 then jsonb_build_object('computed', x.cmp) else '{}'::jsonb end
             || case when x.code = '21~' then jsonb_build_object('reclassified', true) else '{}'::jsonb end
             order by x.code collate "C") as rows
      from s x
     where p_level is null or x.lvl <= p_level
     group by x.dim),
  -- totals over leaves only (groups would count twice), whatever the level filter shows
  tj as (
    select x.dim,
           coalesce(sum(x.md) filter (where not x.is_group), 0) as dr,
           coalesce(sum(x.mc) filter (where not x.is_group), 0) as cr,
           coalesce(sum(x.cd) filter (where not x.is_group), 0) as cd,
           coalesce(sum(x.cc) filter (where not x.is_group), 0) as cc,
           coalesce(sum(x.bal) filter (where not x.is_group and x.type = 'asset'), 0) as assets,
           coalesce(sum(x.bal) filter (where not x.is_group and x.type = 'liability'), 0) as liabilities,
           coalesce(sum(x.bal) filter (where not x.is_group and x.type = 'equity'), 0) as equity,
           coalesce(sum(x.bal) filter (where not x.is_group and x.type = 'revenue'), 0) as revenue,
           coalesce(sum(x.bal) filter (where not x.is_group and x.type = 'expense'), 0) as expense,
           coalesce(sum(x.bal) filter (where not x.is_group and x.type = 'expense' and starts_with(x.code, '51')), 0) as cos,
           coalesce(sum(x.cmp) filter (where not x.is_group), 0) as earn,
           coalesce(sum(x.od + x.md - x.oc - x.mc) filter (where x.system_key = 'opening_balance'), 0) as obal
      from s x group by x.dim),
  dims as (
    select null::uuid as dim, null::text as nm, null::text as code
    union all
    select b.id, b.name_ar, b.code
      from public.branches b where b.company_id = p_company and p_by_branch and b.id = any (p_branches)),
  dj as (
    select d.dim, d.nm, d.code, coalesce(t.obal, 0) as obal,
           jsonb_build_object(
             'rows', coalesce(r.rows, '[]'::jsonb),
             'totals', case p_kind
               when 'tb' then jsonb_build_object(
                 'debit', coalesce(t.dr, 0), 'credit', coalesce(t.cr, 0),
                 'closing_debit', coalesce(t.cd, 0), 'closing_credit', coalesce(t.cc, 0),
                 'balanced', coalesce(t.dr, 0) = coalesce(t.cr, 0) and coalesce(t.cd, 0) = coalesce(t.cc, 0))
               when 'is' then jsonb_build_object(
                 'revenue', coalesce(t.revenue, 0), 'cost_of_sales', coalesce(t.cos, 0),
                 'gross_profit', coalesce(t.revenue, 0) - coalesce(t.cos, 0), 'expense', coalesce(t.expense, 0),
                 'net_income', coalesce(t.revenue, 0) - coalesce(t.expense, 0))
               else jsonb_build_object(
                 'assets', coalesce(t.assets, 0), 'liabilities', coalesce(t.liabilities, 0), 'equity', coalesce(t.equity, 0),
                 'liabilities_and_equity', coalesce(t.liabilities, 0) + coalesce(t.equity, 0),
                 'current_year_earnings', coalesce(t.earn, 0),
                 'difference', coalesce(t.assets, 0) - coalesce(t.liabilities, 0) - coalesce(t.equity, 0),
                 'balanced', coalesce(t.assets, 0) = coalesce(t.liabilities, 0) + coalesce(t.equity, 0))
             end) as j
      from dims d
      left join rj r on r.dim is not distinct from d.dim
      left join tj t on t.dim is not distinct from d.dim)
  select x.j
         || case p_kind when 'bs' then jsonb_build_object('as_of', p_to)
                        else jsonb_build_object('from', p_from, 'to', p_to) end
         || jsonb_build_object('warnings',
              case when p_kind <> 'is' and x.obal <> 0
                   then jsonb_build_array(jsonb_build_object('code', 'OPENING_NOT_ZERO', 'balance', x.obal,
                          'side', case when x.obal > 0 then 'debit' else 'credit' end))
                   else '[]'::jsonb end
              || case when p_kind <> 'is' and v_all and i.b <> 0
                      then jsonb_build_array(jsonb_build_object('code', 'INTERBRANCH_NOT_ZERO', 'balance', i.b,
                             'side', case when i.b > 0 then 'debit' else 'credit' end))
                      else '[]'::jsonb end)
         || case when p_by_branch
                 then jsonb_build_object('branches', coalesce(
                        (select jsonb_agg(jsonb_build_object('branch_id', y.dim, 'branch_name', y.nm) || y.j order by y.code)
                           from dj y where y.dim is not null), '[]'::jsonb))
                 else '{}'::jsonb end
    into v_res
    from dj x cross join ibx i where x.dim is null;
  return v_res;
end $$;

revoke execute on function private.report_args(uuid, uuid, jsonb, text),
  private.report_ledger(uuid, uuid[], date, date, boolean, uuid[], text[], boolean, boolean),
  private.report_statement(uuid, text, uuid[], date, date, int, boolean) from public, anon, authenticated;

-- ================================================================ report_trial_balance
-- {from, to, rows:[{account_id, parent_id, code, name_ar, name_en, type, is_group, level, system_key, opening, debit,
--   credit, balance, closing_debit, closing_credit}], totals:{debit, credit, closing_debit, closing_credit, balanced},
--   warnings, branches? }. opening / balance are signed to the section; debit / credit are the movement from..to.
create or replace function public.report_trial_balance(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tb');
  return private.report_statement(p_company_id, 'tb', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch);
end $$;

-- ================================================================ report_income_statement
-- {from, to, rows (revenue and expense tree; debit / credit = movement, balance signed to the section), totals:{revenue,
--   cost_of_sales (codes 51..), gross_profit, expense, net_income}, warnings: [], branches? }. year_close entries are left out.
create or replace function public.report_income_statement(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'is');
  return private.report_statement(p_company_id, 'is', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch);
end $$;

-- ================================================================ report_balance_sheet
-- {as_of, rows (asset / liability / equity tree, cumulative; 3213 carries `computed`), totals:{assets, liabilities, equity,
--   liabilities_and_equity, current_year_earnings, difference, balanced}, warnings, branches? }. p_filters.as_of (or `to`).
create or replace function public.report_balance_sheet(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'bs');
  return private.report_statement(p_company_id, 'bs', v_a.o_branches, v_a.o_from, v_a.o_to, v_a.o_level, v_a.o_by_branch);
end $$;

-- ================================================================ report_general_ledger
-- p_filters: account_id (required; a group account lists every account under it), from, to, branch_ids, limit (integer
-- 1..500, default 200) and after = {entry_date, number, line_no} (the `next` of the previous page).
-- {from, to, limit, account:{id, code, name_ar, name_en, type, is_group}, opening_balance, closing_balance,
--   rows:[{entry_id, number, entry_date, line_no, account_id, account_code, branch_id, source_type, description, memo,
--   party_type, party_id, currency, amount_currency, debit, credit, balance, counterparty_branch_id}], next,
--   totals:{opening, debit, credit, closing}}. counterparty_branch_id is the other branch of a 1155 line (I), else null.
-- Keyset paging in (entry_date, entry number, line_no) (the number is unique per company). A page's opening_balance is
-- everything before its first line within the filters (history before `from` included) and its closing_balance the running
-- balance after its last line, so pages chain exactly; `next` is null on the last page. totals cover the whole range
-- (opening = before `from`). All balances are SDG, signed to the section. For a non-SDG account the page also carries
-- currency, opening_balance_currency, closing_balance_currency, each row balance_currency, and totals.closing_currency
-- (from journal_lines.amount_currency).
create or replace function public.report_general_ledger(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_acc public.accounts%rowtype;
  v_ids uuid[];
  v_sg int;
  v_cur boolean;
  v_pre numeric;
  v_dr numeric;
  v_cr numeric;
  v_cursor numeric;
  v_cpre numeric;
  v_crng numeric;
  v_ccur numeric;
  v_open numeric;
  v_copen numeric;
  v_rows jsonb;
  v_pnet numeric;
  v_pcs numeric;
  v_next jsonb;
  v_res jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'gl');
  if v_a.o_account is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'required')))::text;
  end if;
  select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_a.o_account;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_sg := case when v_acc.type in ('asset', 'expense') then 1 else -1 end;
  v_cur := v_acc.currency <> 'SDG';
  v_ids := array(select a.id from public.accounts a
                  where a.company_id = p_company_id and starts_with(a.code, v_acc.code));

  -- query 1: opening before `from`, the whole range, and everything up to the cursor
  select coalesce(sum(l.debit - l.credit) filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.entry_date >= v_a.o_from
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0)
    into v_pre, v_dr, v_cr, v_cursor, v_cpre, v_crng, v_ccur
    from public.journal_lines l
    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
   where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
     and l.entry_date <= v_a.o_to;

  v_open := v_pre + v_cursor;
  v_copen := v_cpre + v_ccur;

  -- query 2: the page (one probe row more than the limit tells whether there is a next page)
  with p as (
    select l.entry_id, e.number, l.entry_date, l.line_no, l.account_id, a.code, l.branch_id, e.source_type,
           e.description, l.memo, l.party_type, l.party_id, l.currency, l.amount_currency, l.debit, l.credit,
           l.counterparty_branch_id,
           case when l.debit > 0 then l.amount_currency else - l.amount_currency end as cs
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
      join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
     where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
       and l.entry_date >= v_a.o_from and l.entry_date <= v_a.o_to
       and (v_a.o_after_date is null
            or (l.entry_date, e.number, l.line_no) > (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line))
     order by l.entry_date, e.number, l.line_no
     limit v_a.o_limit + 1),
  w as (
    select p.*, row_number() over (order by p.entry_date, p.number, p.line_no) as rn,
           sum(p.debit - p.credit) over (order by p.entry_date, p.number, p.line_no) as run,
           sum(p.cs) over (order by p.entry_date, p.number, p.line_no) as crun
      from p)
  select coalesce(jsonb_agg(jsonb_build_object(
           'entry_id', t.entry_id, 'number', t.number, 'entry_date', t.entry_date, 'line_no', t.line_no,
           'account_id', t.account_id, 'account_code', t.code, 'branch_id', t.branch_id,
           'source_type', t.source_type, 'description', t.description, 'memo', t.memo,
           'party_type', t.party_type, 'party_id', t.party_id, 'currency', t.currency,
           'amount_currency', t.amount_currency, 'debit', t.debit, 'credit', t.credit,
           'balance', v_sg * (v_open + t.run), 'counterparty_branch_id', t.counterparty_branch_id)
           || case when v_cur then jsonb_build_object('balance_currency', v_sg * (v_copen + t.crun)) else '{}'::jsonb end
           order by t.rn) filter (where t.rn <= v_a.o_limit), '[]'::jsonb),
         coalesce(sum(t.debit - t.credit) filter (where t.rn <= v_a.o_limit), 0),
         coalesce(sum(t.cs) filter (where t.rn <= v_a.o_limit), 0),
         case when count(*) > v_a.o_limit
              then (select jsonb_build_object('entry_date', x.entry_date, 'number', x.number, 'line_no', x.line_no)
                      from w x where x.rn = v_a.o_limit) end
    into v_rows, v_pnet, v_pcs, v_next
    from w t;

  v_res := jsonb_build_object(
    'from', v_a.o_from, 'to', v_a.o_to, 'limit', v_a.o_limit,
    'account', jsonb_build_object('id', v_acc.id, 'code', v_acc.code, 'name_ar', v_acc.name_ar, 'name_en', v_acc.name_en,
                                  'type', v_acc.type, 'is_group', v_acc.is_group),
    'opening_balance', v_sg * v_open,
    'closing_balance', v_sg * (v_open + v_pnet),
    'rows', v_rows,
    'next', v_next,
    'totals', jsonb_build_object('opening', v_sg * v_pre, 'debit', v_dr, 'credit', v_cr, 'closing', v_sg * (v_pre + v_dr - v_cr)));
  if v_cur then
    v_res := v_res || jsonb_build_object('currency', v_acc.currency,
                                         'opening_balance_currency', v_sg * v_copen,
                                         'closing_balance_currency', v_sg * (v_copen + v_pcs))
                   || jsonb_build_object('totals', v_res -> 'totals' || jsonb_build_object(
                        'opening_currency', v_sg * v_cpre, 'closing_currency', v_sg * (v_cpre + v_crng)));
  end if;
  return v_res;
end $$;

-- ================================================================ report_cash_movement
-- {from, to, rows:[{cash_account_id, account_id, code, name, kind, currency, branch_id, branch_name, base_currency:'SDG',
--   opening, in, out, closing, currency_amounts?}], totals:{opening, in, out, closing}} over the boxes and banks (cash_accounts)
-- of the caller's branches. opening / in / out / closing and totals are SDG (base) from the lines of those branches; a
-- non-SDG box also has currency_amounts:{currency, opening, in, out, closing} in its own currency (amount_currency). Inactive boxes appear only when they moved.
create or replace function public.report_cash_movement(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'cash');

  with boxes as (
    select ca.id, ca.account_id, ca.kind, ca.name, ca.currency, ca.branch_id, ca.is_active, a.code, b.name_ar as branch_name
      from public.cash_accounts ca
      join public.accounts a on a.company_id = ca.company_id and a.id = ca.account_id
      join public.branches b on b.company_id = ca.company_id and b.id = ca.branch_id
     where ca.company_id = p_company_id and ca.branch_id = any (v_a.o_branches)),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from boxes x), null, true, false)),
  r as (
    select x.*, coalesce(l.open_dr - l.open_cr, 0) as opening, coalesce(l.mov_dr, 0) as mdr, coalesce(l.mov_cr, 0) as mcr,
           coalesce(l.cur_open, 0) as c_open, coalesce(l.cur_in, 0) as c_in, coalesce(l.cur_out, 0) as c_out
      from boxes x left join led l on l.a_id = x.account_id
     where x.is_active or l.a_id is not null)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'cash_account_id', r.id, 'account_id', r.account_id, 'code', r.code, 'name', r.name, 'kind', r.kind,
               'currency', r.currency, 'branch_id', r.branch_id, 'branch_name', r.branch_name,
               'base_currency', 'SDG', 'opening', r.opening, 'in', r.mdr, 'out', r.mcr, 'closing', r.opening + r.mdr - r.mcr)
               || case when r.currency <> 'SDG'
                       then jsonb_build_object('currency_amounts', jsonb_build_object('currency', r.currency,
                              'opening', r.c_open, 'in', r.c_in, 'out', r.c_out, 'closing', r.c_open + r.c_in - r.c_out))
                       else '{}'::jsonb end
               order by r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'opening', coalesce(sum(r.opening), 0), 'in', coalesce(sum(r.mdr), 0), 'out', coalesce(sum(r.mcr), 0),
               'closing', coalesce(sum(r.opening + r.mdr - r.mcr), 0)))
    into v_res from r;
  return v_res;
end $$;

-- ================================================================ report_tax
-- {from, to, rows:[{account_id, code, name_ar, name_en, kind: 'output'|'input', debit, credit, net}], totals:{output, input,
--   net_payable}} for the window: output accounts = the tax_output key / mapping and every taxes.account_out (net = credit -
-- debit), input accounts = tax_input and every taxes.account_in (net = debit - credit); net_payable = output - input.
create or replace function public.report_tax(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tax');

  with tx as (
    select a.id as account_id, 'output'::text as kind from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_output'
    union
    select m.account_id, 'output' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_output'
    union
    select t.account_out, 'output' from public.taxes t
     where t.company_id = p_company_id and t.account_out is not null
    union
    select a.id, 'input' from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_input'
    union
    select m.account_id, 'input' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_input'
    union
    select t.account_in, 'input' from public.taxes t
     where t.company_id = p_company_id and t.account_in is not null),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from tx x), null, false, false)),
  r as (
    select x.kind, a.id, a.code, a.name_ar, a.name_en, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.kind = 'output' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as net
      from tx x
      join public.accounts a on a.company_id = p_company_id and a.id = x.account_id
      left join led l on l.a_id = x.account_id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en, 'kind', r.kind,
               'debit', r.dr, 'credit', r.cr, 'net', r.net) order by (r.kind = 'input'), r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'output', coalesce(sum(r.net) filter (where r.kind = 'output'), 0),
               'input', coalesce(sum(r.net) filter (where r.kind = 'input'), 0),
               'net_payable', coalesce(sum(r.net) filter (where r.kind = 'output'), 0)
                              - coalesce(sum(r.net) filter (where r.kind = 'input'), 0)))
    into v_res from r;
  return v_res;
end $$;

-- ================================================================ report_fx_differences
-- {from, to, rows:[{key: 'fx_gain'|'fx_loss', account_id, code, name_ar, name_en, debit, credit, amount}], totals:{fx_gain,
--   fx_loss, net}}: gain = credit - debit of 4211, loss = debit - credit of 5511, net = gain - loss, for the window.
create or replace function public.report_fx_differences(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'fx');

  with acc as (
    select a.id, a.system_key, a.code, a.name_ar, a.name_en from public.accounts a
     where a.company_id = p_company_id and a.system_key in ('fx_gain', 'fx_loss')),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.id from acc x), null, false, false)),
  r as (
    select x.*, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.system_key = 'fx_gain' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as amount
      from acc x left join led l on l.a_id = x.id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'key', r.system_key, 'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en,
               'debit', r.dr, 'credit', r.cr, 'amount', r.amount) order by (r.system_key = 'fx_loss')), '[]'::jsonb),
           'totals', jsonb_build_object(
               'fx_gain', coalesce(sum(r.amount) filter (where r.system_key = 'fx_gain'), 0),
               'fx_loss', coalesce(sum(r.amount) filter (where r.system_key = 'fx_loss'), 0),
               'net', coalesce(sum(r.amount) filter (where r.system_key = 'fx_gain'), 0)
                      - coalesce(sum(r.amount) filter (where r.system_key = 'fx_loss'), 0)))
    into v_res from r;
  return v_res;
end $$;

-- ================================================================ report_interbranch (Task 7b)
-- p_filters {as_of? (or to), branch_ids?}. The 1155 (interbranch) balance of every branch in the caller's scope toward
-- each other branch, cumulative to as_of:
-- {as_of, rows:[{branch_id, branch_name, counterparty_branch_id, counterparty_name, balance, side}],
--  pairs:[{branch_a, branch_b, a_toward_b, b_toward_a, matched}], totals:{company_balance}, warnings}.
--  * balance = debit - credit (SDG); side 'debit' = the branch is owed by the counterparty («له على»), 'credit' = it owes
--    the counterparty («عليه لـ»). Zero balances are not listed. Rows are ordered by branch code, then counterparty code.
--  * pairs: only when BOTH branches are in scope (branch_a has the lower code); matched = a_toward_b + b_toward_a = 0.
--  * totals.company_balance: the sum over the branches in scope (never a figure of a branch out of scope); with the whole
--    company in scope it is the company balance of 1155, and when it is not zero warnings holds INTERBRANCH_NOT_ZERO.
create or replace function public.report_interbranch(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_ib uuid;
  v_all boolean;
  v_res jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'bs');
  select a.id into v_ib from public.accounts a where a.company_id = p_company_id and a.system_key = 'interbranch';
  select count(*) = cardinality(v_a.o_branches) into v_all from public.branches b where b.company_id = p_company_id;

  with bal as (
    select l.branch_id as br, l.counterparty_branch_id as cp, sum(l.debit) - sum(l.credit) as b
      from public.journal_lines l
     where l.company_id = p_company_id and l.account_id = v_ib
       and l.branch_id = any (v_a.o_branches) and l.entry_date <= v_a.o_to
     group by l.branch_id, l.counterparty_branch_id
    having sum(l.debit) - sum(l.credit) <> 0),
  rws as (
    select x.br, x.cp, x.b, b1.name_ar as bn, b1.code as bc, b2.name_ar as cn, b2.code as cc
      from bal x
      join public.branches b1 on b1.company_id = p_company_id and b1.id = x.br
      join public.branches b2 on b2.company_id = p_company_id and b2.id = x.cp),
  -- unordered pairs of in-scope branches with a balance in either direction, branch_a = the lower code
  pk as (
    select distinct case when x.bc < x.cc then x.br else x.cp end as pa, case when x.bc < x.cc then x.cp else x.br end as pb,
           least(x.bc, x.cc) as pc, greatest(x.bc, x.cc) as qc
      from rws x
     where x.cp = any (v_a.o_branches)),
  prs as (
    select k.pa, k.pb, k.pc, k.qc,
           coalesce((select y.b from bal y where y.br = k.pa and y.cp = k.pb), 0) as ab,
           coalesce((select y.b from bal y where y.br = k.pb and y.cp = k.pa), 0) as ba
      from pk k)
  select jsonb_build_object(
           'as_of', v_a.o_to,
           'rows', coalesce((select jsonb_agg(jsonb_build_object(
                       'branch_id', r.br, 'branch_name', r.bn, 'counterparty_branch_id', r.cp, 'counterparty_name', r.cn,
                       'balance', r.b, 'side', case when r.b > 0 then 'debit' else 'credit' end)
                       order by r.bc collate "C", r.cc collate "C") from rws r), '[]'::jsonb),
           'pairs', coalesce((select jsonb_agg(jsonb_build_object(
                       'branch_a', p.pa, 'branch_b', p.pb, 'a_toward_b', p.ab, 'b_toward_a', p.ba, 'matched', p.ab + p.ba = 0)
                       order by p.pc collate "C", p.qc collate "C") from prs p), '[]'::jsonb),
           'totals', jsonb_build_object('company_balance', t.tb),
           'warnings', case when v_all and t.tb <> 0
                            then jsonb_build_array(jsonb_build_object('code', 'INTERBRANCH_NOT_ZERO', 'balance', t.tb,
                                   'side', case when t.tb > 0 then 'debit' else 'credit' end))
                            else '[]'::jsonb end)
    into v_res
    from (select coalesce(sum(z.b), 0) as tb from bal z) t;
  return v_res;
end $$;

revoke execute on function public.report_trial_balance(uuid, jsonb), public.report_general_ledger(uuid, jsonb),
  public.report_income_statement(uuid, jsonb), public.report_balance_sheet(uuid, jsonb),
  public.report_cash_movement(uuid, jsonb), public.report_tax(uuid, jsonb),
  public.report_fx_differences(uuid, jsonb), public.report_interbranch(uuid, jsonb) from public, anon;
grant execute on function public.report_trial_balance(uuid, jsonb), public.report_general_ledger(uuid, jsonb),
  public.report_income_statement(uuid, jsonb), public.report_balance_sheet(uuid, jsonb),
  public.report_cash_movement(uuid, jsonb), public.report_tax(uuid, jsonb),
  public.report_fx_differences(uuid, jsonb), public.report_interbranch(uuid, jsonb) to authenticated;
