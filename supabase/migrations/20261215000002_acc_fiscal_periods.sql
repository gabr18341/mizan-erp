-- T002 Task 2: fiscal years and periods (PRD 02 §4, TRD 01 §10, database.md §2).
-- Adds public.fiscal_years, public.fiscal_periods, private.assert_period_open, private.first_open_date,
-- the RPCs fiscal_period_close / fiscal_period_reopen, gives every existing company its current fiscal year,
-- and re-defines onboarding_create_company (same signature) to create the year and its 12 periods.
-- fiscal_year_close needs the journal engine and is added in Task 4 (20261215000004_acc_journals.sql).
-- Task 4 amendment E (edited in place, nothing applied yet): private.ensure_fiscal_year creates the calendar year right
-- after the latest one on demand; assert_period_open calls it before reporting no_fiscal_period.
-- Decisions: a date with no period => VALIDATION_FAILED (no_fiscal_period); first_open_date with no open period on or
-- after the date => PERIOD_CLOSED (no_open_period); close/reopen are idempotent; reopen is owner-only with a reason.
-- The onboarding body below is an exact copy of its latest definition (20261215000001_acc_accounts_mappings.sql)
-- plus the block marked "T002 Task 2".

-- ================================================================ fiscal_years
create table public.fiscal_years (
  id         uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.companies (id) on delete restrict,
  start_date date not null,
  end_date   date not null,
  status     text not null default 'open' check (status in ('open', 'closed')),
  created_at timestamptz not null default now(),
  created_by uuid,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  check (end_date > start_date),
  unique (company_id, start_date),
  unique (company_id, id)  -- target of the composite FK that keeps periods inside the same company
);

-- ================================================================ fiscal_periods
create table public.fiscal_periods (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  fiscal_year_id uuid not null,
  start_date     date not null,
  end_date       date not null,
  status         text not null default 'open' check (status in ('open', 'closed')),
  closed_at      timestamptz,
  closed_by      uuid,
  created_at     timestamptz not null default now(),
  created_by     uuid,
  updated_at     timestamptz not null default now(),
  updated_by     uuid,
  check (end_date >= start_date),
  check ((status = 'closed') = (closed_at is not null)),
  unique (company_id, start_date),
  foreign key (company_id, fiscal_year_id) references public.fiscal_years (company_id, id) on delete restrict
);
create index fiscal_periods_year_idx on public.fiscal_periods (company_id, fiscal_year_id);
-- The date lookups (assert_period_open / first_open_date) use unique (company_id, start_date), which leads with
-- company_id. Periods are created only by onboarding, the backfill below and (Task 4) fiscal_year_close, always as
-- twelve calendar months, so they do not overlap by construction.

-- ================================================================ RLS, grants, audit
alter table public.fiscal_years enable row level security;
alter table public.fiscal_periods enable row level security;
alter table public.fiscal_years force row level security;
alter table public.fiscal_periods force row level security;

revoke all on public.fiscal_years, public.fiscal_periods from public, anon, authenticated;
grant select on public.fiscal_years, public.fiscal_periods to authenticated;

create policy fiscal_years_select on public.fiscal_years
  for select to authenticated using ((select private.is_member(company_id)));
create policy fiscal_periods_select on public.fiscal_periods
  for select to authenticated using ((select private.is_member(company_id)));

create trigger audit_fiscal_years after insert or update or delete on public.fiscal_years
  for each row execute function private.audit_trigger();
create trigger audit_fiscal_periods after insert or update or delete on public.fiscal_periods
  for each row execute function private.audit_trigger();

-- ================================================================ backfill
-- Companies created before this migration get the current calendar year (company timezone), 12 open months.
with c as (
  select co.id as company_id, extract(year from (now() at time zone co.timezone))::int as yr
    from public.companies co
   where not exists (select 1 from public.fiscal_years f where f.company_id = co.id)),
y as (
  insert into public.fiscal_years (company_id, start_date, end_date)
  select c.company_id, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31) from c
  returning id, company_id, start_date)
insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
select y.company_id, y.id,
       (y.start_date + make_interval(months => m.n))::date,
       ((y.start_date + make_interval(months => m.n + 1))::date - 1)
  from y cross join generate_series(0, 11) as m(n);

-- ================================================================ private.ensure_fiscal_year
-- The fiscal year that contains p_date. When there is none and p_date falls in the calendar year right after the latest
-- year of the company, that year is created (January-December, 12 open monthly periods, as onboarding builds it) without
-- requiring the previous year to be closed. Any other date: null (the caller reports no_fiscal_period).
-- Used by assert_period_open (posting on 1 January) and fiscal_year_close (the next year must exist).
-- The advisory lock serializes two postings that both reach a new year; the second one finds the year.
create or replace function private.ensure_fiscal_year(p_company uuid, p_date date)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_last date;
  v_year int;
begin
  if p_company is null or p_date is null then
    return null;
  end if;
  select f.id into v_id from public.fiscal_years f
   where f.company_id = p_company and f.start_date <= p_date and f.end_date >= p_date;
  if v_id is not null then
    return v_id;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('fiscal_years:' || p_company::text, 0));
  select f.id into v_id from public.fiscal_years f
   where f.company_id = p_company and f.start_date <= p_date and f.end_date >= p_date;
  if v_id is not null then
    return v_id;
  end if;

  select max(f.end_date) into v_last from public.fiscal_years f where f.company_id = p_company;
  v_year := extract(year from p_date)::int;
  if v_last is null or v_last <> make_date(v_year - 1, 12, 31) then
    return null;
  end if;

  insert into public.fiscal_years (company_id, start_date, end_date, created_by)
  values (p_company, make_date(v_year, 1, 1), make_date(v_year, 12, 31), auth.uid())
  returning id into v_id;
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select p_company, v_id,
         (make_date(v_year, 1, 1) + make_interval(months => m.n))::date,
         ((make_date(v_year, 1, 1) + make_interval(months => m.n + 1))::date - 1),
         auth.uid()
    from generate_series(0, 11) as m(n);
  return v_id;
end $$;

-- ================================================================ private.assert_period_open
-- The posting engine calls this inside the posting transaction. FOR SHARE on the period row: a concurrent
-- fiscal_period_close (FOR UPDATE) waits for the posting to finish, and a posting that starts after the close
-- committed sees 'closed'. Many postings share the lock without blocking each other.
-- A date that belongs to no period is a data problem, not a closed period: VALIDATION_FAILED -- except a date in the
-- calendar year right after the latest year, which is created on demand (ensure_fiscal_year, amendment E).
create or replace function private.assert_period_open(p_company uuid, p_date date)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_status text;
begin
  if p_company is null or p_date is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'date', 'code', 'invalid')))::text;
  end if;

  select p.status into v_status
    from public.fiscal_periods p
   where p.company_id = p_company and p.start_date <= p_date and p.end_date >= p_date
   for share;
  if v_status is null and private.ensure_fiscal_year(p_company, p_date) is not null then
    select p.status into v_status
      from public.fiscal_periods p
     where p.company_id = p_company and p.start_date <= p_date and p.end_date >= p_date
     for share;
  end if;
  if v_status is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'date', 'code', 'no_fiscal_period')))::text;
  end if;
  if v_status <> 'open' then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED',
      detail = jsonb_build_object('date', p_date)::text;
  end if;
end $$;

-- ================================================================ private.first_open_date
-- For a late offline POS invoice (PRD 02 §4): p_date itself when its period is open, otherwise the start of the
-- first open period after it. No open period on or after the date: PERIOD_CLOSED (reason no_open_period), so the
-- result is always a date the engine can post to. Advisory (no lock): the posting still calls assert_period_open.
create or replace function private.first_open_date(p_company uuid, p_date date)
returns date
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_date date;
begin
  if p_company is null or p_date is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'date', 'code', 'invalid')))::text;
  end if;

  select greatest(p.start_date, p_date) into v_date
    from public.fiscal_periods p
   where p.company_id = p_company and p.status = 'open' and p.end_date >= p_date
   order by p.start_date
   limit 1;
  if v_date is null then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED',
      detail = jsonb_build_object('date', p_date, 'reason', 'no_open_period')::text;
  end if;
  return v_date;
end $$;

revoke execute on function private.ensure_fiscal_year(uuid, date), private.assert_period_open(uuid, date),
  private.first_open_date(uuid, date) from public, anon, authenticated;

-- ================================================================ fiscal_period_close
create or replace function public.fiscal_period_close(p_company_id uuid, p_period_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cur public.fiscal_periods%rowtype;
begin
  perform private.authorize(p_company_id, 'accounting.period.close');

  -- waits for postings that hold the share lock; afterwards assert_period_open sees 'closed'
  select * into v_cur from public.fiscal_periods p
   where p.id = p_period_id and p.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_cur.status = 'open' then
    update public.fiscal_periods p
       set status = 'closed', closed_at = now(), closed_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
     where p.id = p_period_id and p.company_id = p_company_id;
  end if;

  return jsonb_build_object('id', p_period_id, 'status', 'closed');
end $$;

-- ================================================================ fiscal_period_reopen
-- Owner only (PRD 02 §4); the reason is mandatory and goes to the audit log as a 'period_reopen' event.
create or replace function public.fiscal_period_reopen(p_company_id uuid, p_period_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_reason text;
  v_cur public.fiscal_periods%rowtype;
begin
  v_member := private.authorize(p_company_id, 'accounting.period.close');
  if not exists (select 1 from public.company_members m
                  where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  v_reason := regexp_replace(p_reason, '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select * into v_cur from public.fiscal_periods p
   where p.id = p_period_id and p.company_id = p_company_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_cur.status = 'closed' then
    -- a closed year is final: its closing entry would no longer match the books
    if exists (select 1 from public.fiscal_years f
                where f.id = v_cur.fiscal_year_id and f.company_id = p_company_id and f.status = 'closed') then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'period', 'code', 'year_closed')))::text;
    end if;

    update public.fiscal_periods p
       set status = 'open', closed_at = null, closed_by = null, updated_at = now(), updated_by = auth.uid()
     where p.id = p_period_id and p.company_id = p_company_id;

    perform private.audit_event(p_company_id, 'period_reopen', 'fiscal_periods', p_period_id, null,
      jsonb_build_object('reason', v_reason, 'start_date', v_cur.start_date, 'end_date', v_cur.end_date));
  end if;

  return jsonb_build_object('id', p_period_id, 'status', 'open');
end $$;

revoke execute on function public.fiscal_period_close(uuid, uuid),
  public.fiscal_period_reopen(uuid, uuid, text) from public, anon;
grant execute on function public.fiscal_period_close(uuid, uuid),
  public.fiscal_period_reopen(uuid, uuid, text) to authenticated;

-- ================================================================ onboarding_create_company
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  -- ---------------------------------------------------------------- T002 Task 1: chart of accounts
  -- Template by activity ('other' uses the supermarket one), then one company-level mapping per system key.
  -- Later T002 tasks append their onboarding steps below this block (fiscal year, cash box, ...).
  with t as (
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  -- ---------------------------------------------------------------- T002 Task 2: fiscal year
  -- The current calendar year in the company's timezone (default Africa/Khartoum), January-December,
  -- with twelve open monthly periods.
  with c as (
    select extract(year from (now() at time zone co.timezone))::int as yr
      from public.companies co where co.id = v_company),
  y as (
    insert into public.fiscal_years (company_id, start_date, end_date, created_by)
    select v_company, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31), v_uid from c
    returning id, start_date)
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select v_company, y.id,
         (y.start_date + make_interval(months => m.n))::date,
         ((y.start_date + make_interval(months => m.n + 1))::date - 1),
         v_uid
    from y cross join generate_series(0, 11) as m(n);
  -- ---------------------------------------------------------------- end T002 Task 2

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;
