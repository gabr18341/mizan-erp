-- T002 Task 3: exchange rates and the money rounding library (PRD 02, TRD 03 §4, database.md §2).
-- Adds public.exchange_rates (append-only history), the RPC exchange_rate_set, and the private helpers the
-- journal engine (Task 4) consumes: round_money, round_to_step, current_rate, rate_age_minutes.
-- Decisions: USD is the only supported rate currency against the base SDG (SDG is always 1 and cannot be set);
-- rates are entered manually and are never updated or deleted (a new rate is a new row); a rate older than 24 hours
-- is a RATE_STALE warning raised by the engine from rate_age_minutes, not an error here.
-- The rate limit rule 'rpc:exchange_rate_set' (company, 60/hour) already exists in private.rate_limit_rules.

-- ================================================================ exchange_rates
create table public.exchange_rates (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  currency     text not null check (currency = 'USD'),
  rate         numeric(20, 8) not null check (rate > 0),  -- SDG per 1 unit of currency
  effective_at timestamptz not null default now(),
  entered_by   uuid,
  created_at   timestamptz not null default now()
);
-- current_rate / rate_age_minutes: latest rate at or before an instant, per company and currency
create index exchange_rates_lookup_idx on public.exchange_rates (company_id, currency, effective_at desc);

-- ================================================================ RLS, grants, audit
alter table public.exchange_rates enable row level security;
alter table public.exchange_rates force row level security;

revoke all on public.exchange_rates from public, anon, authenticated;
grant select on public.exchange_rates to authenticated;

create policy exchange_rates_select on public.exchange_rates
  for select to authenticated using ((select private.is_member(company_id)));

-- append-only table: in practice only inserts happen (through exchange_rate_set); the standard trigger is attached
-- anyway (DB invariant 12) so a privileged correction would be audited too
create trigger audit_exchange_rates after insert or update or delete on public.exchange_rates
  for each row execute function private.audit_trigger();

-- ================================================================ private.round_money
-- Half-up: ties go away from zero, also for negatives (2.005 -> 2.01, -2.005 -> -2.01). numeric round() does exactly
-- that. Shares its test vectors with src/lib/money (vectors.json).
create or replace function private.round_money(p_value numeric, p_scale int default 2)
returns numeric
language sql immutable set search_path = ''
as $$ select round(p_value, p_scale) $$;

-- ================================================================ private.round_to_step
-- Nearest multiple of p_step, half-up (13249.5 step 50 -> 13250, 13224.99 step 50 -> 13200).
-- A null or zero step rounds to 2 decimals (round_money); a negative step is used by its absolute value.
create or replace function private.round_to_step(p_value numeric, p_step numeric)
returns numeric
language sql immutable set search_path = ''
as $$
  select case when p_step is null or p_step = 0 then private.round_money(p_value)
              else round(p_value / abs(p_step)) * abs(p_step) end
$$;

-- ================================================================ private.current_rate
-- The rate in force at p_at: SDG is always 1; otherwise the latest row with effective_at <= p_at. Two rates on the
-- same day are two rows, the later one wins. p_at is required: the caller reads one instant per document (e.g.
-- clock_timestamp() once) and passes it for every line, so all lines of one entry get the same rate. No clock call
-- inside, hence STABLE. A null p_at is a validation error. No rate (or none yet at p_at) => VALIDATION_FAILED {field: exchange_rate}.
create or replace function private.current_rate(p_company uuid, p_currency text, p_at timestamptz)
returns numeric
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_rate numeric;
begin
  if p_at is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'at', 'code', 'invalid')))::text;
  end if;
  if p_currency = 'SDG' then
    return 1;
  end if;
  if p_company is null or p_currency is distinct from 'USD' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'currency', 'code', 'invalid')))::text;
  end if;

  select x.rate into v_rate
    from public.exchange_rates x
   where x.company_id = p_company and x.currency = p_currency and x.effective_at <= p_at
   order by x.effective_at desc, x.created_at desc, x.id desc
   limit 1;
  if v_rate is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'exchange_rate', 'code', 'missing')))::text;
  end if;
  return v_rate;
end $$;

-- ================================================================ private.rate_age_minutes
-- Whole minutes between the rate in force at p_at and p_at (SDG: 0). null when there is no rate. The engine raises
-- the RATE_STALE warning when this exceeds 1440 (24 hours).
create or replace function private.rate_age_minutes(p_company uuid, p_currency text, p_at timestamptz)
returns int
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_eff timestamptz;
begin
  if p_currency = 'SDG' then
    return 0;
  end if;
  select x.effective_at into v_eff
    from public.exchange_rates x
   where x.company_id = p_company and x.currency = p_currency and x.effective_at <= p_at
   order by x.effective_at desc, x.created_at desc, x.id desc
   limit 1;
  if v_eff is null then
    return null;
  end if;
  return floor(extract(epoch from (p_at - v_eff)) / 60)::int;
end $$;

revoke execute on function private.round_money(numeric, int), private.round_to_step(numeric, numeric),
  private.current_rate(uuid, text, timestamptz), private.rate_age_minutes(uuid, text, timestamptz)
  from public, anon, authenticated;

-- ================================================================ exchange_rate_set
-- Records a new manual rate effective now. History is kept: a new rate is a new row, nothing is updated or deleted.
create or replace function public.exchange_rate_set(p_company_id uuid, p_currency text, p_rate numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_currency text := upper(btrim(p_currency));
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_at timestamptz;
begin
  perform private.authorize(p_company_id, 'rates.manage');
  perform private.hit('c:' || p_company_id::text || ':exchange_rate_set', 60, 3600);

  if v_currency = 'SDG' then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'base_currency');
  elsif v_currency is distinct from 'USD' then
    v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
  end if;
  -- numeric(20,8): > 0, < 1e12, at most 8 decimals
  if p_rate is null or p_rate <= 0 or p_rate >= 1000000000000 or p_rate <> round(p_rate, 8) then
    v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- clock_timestamp(): two calls in one transaction still order correctly
  v_at := clock_timestamp();
  insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
  values (p_company_id, v_currency, p_rate, v_at, auth.uid())
  returning id into v_id;

  return jsonb_build_object('id', v_id, 'currency', v_currency, 'rate', p_rate, 'effective_at', v_at);
end $$;

revoke execute on function public.exchange_rate_set(uuid, text, numeric) from public, anon;
grant execute on function public.exchange_rate_set(uuid, text, numeric) to authenticated;
