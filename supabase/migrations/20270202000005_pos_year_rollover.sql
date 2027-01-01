-- The till on the first days of a new year. A web document dated in a year the company does not have yet makes that year (private.assert_period_open calls
-- private.ensure_fiscal_year). A till document asks private.first_open_date for its date first, and that only read: every sale, drawer movement and shift
-- difference dated from 1 January was refused PERIOD_CLOSED (no_open_period) until some web document of the new year had been posted.
-- Now first_open_date does as assert_period_open does: when it finds no open period it asks ensure_fiscal_year for the year of the date, and looks once more.
-- The year is made only when the company's last year ends on 31 December just before it, once (the advisory lock of ensure_fiscal_year). A date whose own
-- periods are all closed, or a year that does not follow the last one, is refused as before.
-- Here and not in private.pos_doc_date: private.pos_invoice_apply also asks it directly, for a sale a stock count or an opening moves to a later day.
-- Both functions can now write, so they are volatile: a stable one would not see the periods just made. Same signature, security, settings and grants.
-- What is added stands between the marks PYR (scripts/__tests__/pos-year-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ private.first_open_date (latest earlier body: 20261215000002_acc_fiscal_periods.sql)
create or replace function private.first_open_date(p_company uuid, p_date date)
returns date
language plpgsql volatile security definer set search_path = ''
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
/*PYR>*/
  if v_date is null and private.ensure_fiscal_year(p_company, p_date) is not null then
    select greatest(p.start_date, p_date) into v_date
      from public.fiscal_periods p
     where p.company_id = p_company and p.status = 'open' and p.end_date >= p_date
     order by p.start_date
     limit 1;
  end if;
/*<PYR*/
  if v_date is null then
    raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED',
      detail = jsonb_build_object('date', p_date, 'reason', 'no_open_period')::text;
  end if;
  return v_date;
end $$;

alter function private.pos_doc_date(uuid, timestamptz) volatile;
