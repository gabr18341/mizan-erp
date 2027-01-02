-- T013 PR 5b, file 2: «مصاريف الاستيراد» (report_import_expenses), by kind, supplier, shipment or month; distributed and not. It reads; it writes nothing, takes no lock, logs no event.
-- Nothing calls it before the app is updated: safe alone.
-- Decisions:
--  A. Who reads it: who reads report_unallocated_import_expenses (the cost view, and posting purchases or closing periods). Its expenses are the same lines, the distributed ones too: debits on
--     import accounts from a journal, a voucher or a bill.
--  B. All of it as of date_to, today without it: a distribution counts from its day until the day it was cancelled, an expense until the day it was reversed. So, for the same days, «remaining»
--     is that of report_unallocated_import_expenses.
--  C. branch_ids is the branch of the EXPENSE (of its journal line), inside those the reader reaches; never the shipment's.
--  D. The filters choose whole expenses: invoice_id, those with a part on that shipment now; state open, those with something left; distributed, the others. Rows and groups add up to the totals.
--  E. By shipment an expense stands in each of its shipments with its part, and what is left of it in the last group, `none`. A shipment of a branch the reader does not reach keeps its sum
--     under «hidden», with no number and no id; all such are one.
set local lock_timeout = '5s';

-- ================================================================ public.report_import_expenses
create function public.report_import_expenses(p_company_id uuid, p_filters jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  f jsonb := jsonb_strip_nulls(case when jsonb_typeof(p_filters) = 'object' then p_filters end);
  v_errors jsonb;
  v_from date;
  v_to date;
  v_by text;
  v_branches uuid[];
  v_out jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if not private.has_permission(p_company_id, 'purchases.invoice.post') then
    perform private.authorize(p_company_id, 'accounting.period.close', null, false);
  end if;
  select jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) order by q.k) into v_errors from (
    select 'filters' as k, 'invalid' as c where p_filters is not null and f is null
    union all select k, case when k in ('date_from', 'date_to', 'account_id', 'supplier_id', 'invoice_id', 'branch_ids', 'state', 'group_by', 'limit', 'offset') then 'invalid' else 'unknown' end from jsonb_each(f) e(k, v)
     where case when k in ('date_from', 'date_to') then jsonb_typeof(v) <> 'string' or v #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or not pg_input_is_valid(v #>> '{}', 'date')
        when k in ('account_id', 'supplier_id', 'invoice_id') then jsonb_typeof(v) <> 'string' or not pg_input_is_valid(v #>> '{}', 'uuid')
        when k = 'branch_ids' then case when jsonb_typeof(v) <> 'array' then true else jsonb_array_length(v) > 500 or exists (select 1 from jsonb_array_elements(v) b where jsonb_typeof(b) <> 'string' or not pg_input_is_valid(b #>> '{}', 'uuid')) end
        when k = 'state' then v not in ('"all"', '"open"', '"distributed"') when k = 'group_by' then v not in ('"kind"', '"supplier"', '"invoice"', '"month"')
        when k = 'limit' then v #>> '{}' !~ '^[0-9]{1,3}$' or (v #>> '{}')::int not between 1 and 200 when k = 'offset' then v #>> '{}' !~ '^[0-9]{1,7}$' else true end) q;
  if v_errors is null then
    v_from := (f ->> 'date_from')::date;
    v_to := coalesce((f ->> 'date_to')::date, (select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date from public.companies c where c.id = p_company_id));
    v_errors := case when v_from > v_to then '[{"field": "from", "code": "after_to"}]'::jsonb end;
  end if;
  if v_errors is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_by := coalesce(f ->> 'group_by', 'kind');
  select coalesce(array_agg(b.id), '{}') into v_branches from public.branches b where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id)
     and (coalesce(jsonb_array_length(f -> 'branch_ids'), 0) = 0 or b.id in (select (x #>> '{}')::uuid from jsonb_array_elements(f -> 'branch_ids') x));

  with l as materialized (
    select l.id, l.entry_id, l.entry_date, l.debit, l.account_id, l.branch_id, l.currency, l.amount_currency, e.number, e.source_type, e.source_id
      from public.accounts a join public.journal_lines l on l.company_id = a.company_id and l.account_id = a.id join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where a.company_id = p_company_id and a.import_basis is not null and (f ->> 'account_id' is null or a.id = (f ->> 'account_id')::uuid)
       and l.entry_date <= v_to and (v_from is null or l.entry_date >= v_from) and l.branch_id = any (v_branches) and l.debit > 0 and e.source_type in ('manual', 'voucher', 'purchase_expense')
       and not exists (select 1 from public.journal_entries x where x.company_id = p_company_id and x.reversal_of = l.entry_id and x.entry_date <= v_to)),
  p as materialized (                 -- its part on each shipment; those the reader does not reach are one, without a name
    select s.journal_line_id as id, case when private.can_access_branch(p_company_id, d.branch_id) then d.invoice_id end as invoice_id, sum(s.amount_base) as amount, bool_or(d.invoice_id = (f ->> 'invoice_id')::uuid) as asked
      from private.expense_distribution_sources s join private.expense_distributions d on d.company_id = s.company_id and d.id = s.distribution_id
     where s.company_id = p_company_id and s.journal_line_id in (select l.id from l) and d.distribution_date <= v_to and (d.cancel_date is null or d.cancel_date > v_to) group by 1, 2),
  o as materialized (
    select l.*, b.number as bill, b.supplier_id, b.currency as bill_currency, b.amount as bill_amount, coalesce(u.used, 0) as used, l.debit - coalesce(u.used, 0) as remaining
      from l left join public.purchase_expenses b on l.source_type = 'purchase_expense' and b.company_id = p_company_id and b.id = l.source_id
      left join (select p.id, sum(p.amount) as used, bool_or(p.asked and p.invoice_id is not null) as asked from p group by 1) u on u.id = l.id
     where (f ->> 'supplier_id' is null or b.supplier_id = (f ->> 'supplier_id')::uuid) and (f ->> 'invoice_id' is null or u.asked)
       and case f ->> 'state' when 'open' then l.debit > coalesce(u.used, 0) when 'distributed' then l.debit = coalesce(u.used, 0) else true end),
  g as (                              -- one row for each expense in each group it stands in
    select case v_by when 'kind' then o.account_id::text when 'supplier' then o.supplier_id::text else to_char(o.entry_date, 'YYYY-MM') end as key, false as hidden, o.debit as amount, o.used, o.remaining from o where v_by <> 'invoice'
    union all select p.invoice_id::text, p.invoice_id is null, p.amount, p.amount, 0 from o join p on p.id = o.id where v_by = 'invoice'
    union all select null, false, o.remaining, 0, o.remaining from o where v_by = 'invoice' and o.remaining > 0),
  h as (select g.key, g.hidden, count(*) as n, sum(g.amount) as amount, sum(g.used) as used, sum(g.remaining) as remaining from g group by 1, 2),
  page as (select o.*, row_number() over (order by o.entry_date desc, o.number desc, o.id) as rn from o order by rn limit coalesce((f ->> 'limit')::int, 50) offset coalesce((f ->> 'offset')::int, 0))
  select jsonb_build_object(
    'totals', (select jsonb_build_object('count', count(*), 'amount', trim_scale(coalesce(sum(o.debit), 0)), 'distributed', trim_scale(coalesce(sum(o.used), 0)), 'remaining', trim_scale(coalesce(sum(o.remaining), 0))) from o),
    'groups', (select coalesce(jsonb_agg(jsonb_build_object('key', coalesce(h.key, case when h.hidden then 'hidden' else 'none' end), 'count', h.n, 'amount', trim_scale(h.amount), 'distributed', trim_scale(h.used), 'remaining', trim_scale(h.remaining))
          || case when h.hidden then '{"hidden": true}'::jsonb when h.key is null then '{}'::jsonb when v_by = 'kind' then jsonb_build_object('code', a.code, 'name_ar', a.name_ar, 'name_en', a.name_en)
                  when v_by = 'supplier' then jsonb_build_object('name', s.name) when v_by = 'invoice' then jsonb_build_object('number', i.number, 'date', i.invoice_date) else '{}'::jsonb end
          order by h.key is null, h.hidden desc, a.code, s.name, i.invoice_date desc, i.number desc, h.key desc), '[]'::jsonb)
        from h left join public.accounts a on v_by = 'kind' and a.company_id = p_company_id and a.id::text = h.key left join public.suppliers s on v_by = 'supplier' and s.company_id = p_company_id and s.id::text = h.key
        left join public.purchase_invoices i on v_by = 'invoice' and i.company_id = p_company_id and i.id::text = h.key),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('journal_line_id', q.id, 'entry_id', q.entry_id, 'number', q.number, 'document_number', coalesce(q.bill, (select w.number from public.vouchers w
              where q.source_type = 'voucher' and w.company_id = p_company_id and w.id = q.source_id)), 'source_type', q.source_type, 'source_id', q.source_id, 'date', q.entry_date, 'account_id', q.account_id, 'code', a.code,
          'name_ar', a.name_ar, 'name_en', a.name_en, 'supplier', case when s.id is not null then jsonb_build_object('id', s.id, 'name', s.name) end, 'currency', coalesce(q.bill_currency, q.currency),
          'amount_currency', trim_scale(coalesce(q.bill_amount, q.amount_currency)), 'amount', trim_scale(q.debit), 'distributed', trim_scale(q.used), 'remaining', trim_scale(q.remaining),
          'invoices', (select coalesce(jsonb_agg(case when p.invoice_id is null then '{"hidden": true}'::jsonb else jsonb_build_object('id', i.id, 'number', i.number) end || jsonb_build_object('amount', trim_scale(p.amount))
              order by i.invoice_date, i.number), '[]'::jsonb) from p left join public.purchase_invoices i on i.company_id = p_company_id and i.id = p.invoice_id where p.id = q.id)) order by q.rn), '[]'::jsonb)
        from page q join public.accounts a on a.company_id = p_company_id and a.id = q.account_id left join public.suppliers s on s.company_id = p_company_id and s.id = q.supplier_id)) into v_out;
  return v_out;
end $$;
revoke execute on function public.report_import_expenses(uuid, jsonb) from public, anon;
grant execute on function public.report_import_expenses(uuid, jsonb) to authenticated;
