-- T013 PR 4a, file 5: what reads the distributions: those of an invoice, of an expense, or one; and the import expenses not distributed yet, which is also the picker of the window
-- and the warning before a year is closed. Costs only: who does not see them is refused. Volatile, for the rate limit counts only such. Nothing is written: safe alone.
set local lock_timeout = '5s';

-- ================================================================ private.expense_entry_tax: what of an expense's entry stands on a tax account beside it (two callers: both functions below)
create function private.expense_entry_tax(p_company uuid, p_entry uuid, p_branch uuid)
returns numeric
language sql stable security definer set search_path = ''
as $$
  select trim_scale(coalesce(sum(x.debit), 0)) from public.journal_lines x where x.company_id = p_company and x.entry_id = p_entry and x.branch_id = p_branch
     and (x.account_id in (select m.account_id from public.account_mappings m where m.company_id = p_company and m.key = 'tax_input') or x.account_id in (select z.account_in from public.taxes z where z.company_id = p_company))
$$;
revoke execute on function private.expense_entry_tax(uuid, uuid, uuid) from public, anon, authenticated;

-- ================================================================ public.expense_distributions_read: one of invoice_id, distribution_id, entry_id
create function public.expense_distributions_read(p_company_id uuid, p_filters jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_k text := (select min(k) from jsonb_object_keys(case when jsonb_typeof(p_filters) = 'object' then p_filters else '{}' end) k);
  v_id uuid;
  v_branch uuid;
  v_rows jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if not private.has_permission(p_company_id, 'purchases.invoice.post') then
    perform private.authorize(p_company_id, 'purchases.order.create', null, false);
  end if;
  if v_k is null or v_k not in ('invoice_id', 'distribution_id', 'entry_id') or p_filters - v_k <> '{}' or jsonb_typeof(p_filters -> v_k) <> 'string' or not pg_input_is_valid(p_filters ->> v_k, 'uuid') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "filters", "code": "invalid"}]}';
  end if;
  v_id := (p_filters ->> v_k)::uuid;
  if v_k = 'entry_id' then
    perform 1 from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_id and private.can_access_branch(p_company_id, l.branch_id);
  else
    select i.branch_id into v_branch from public.purchase_invoices i where i.company_id = p_company_id
       and i.id = case v_k when 'invoice_id' then v_id else (select d.invoice_id from private.expense_distributions d where d.company_id = p_company_id and d.id = v_id) end;
  end if;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'inventory.cost.view', v_branch, false);
  select coalesce(jsonb_agg(case when private.can_access_branch(p_company_id, d.branch_id) then
        jsonb_build_object('id', d.id, 'number', d.number, 'status', d.status, 'distribution_date', d.distribution_date, 'amount', d.amount_base, 'transit', d.transit_amount, 'inventory', d.inventory_amount,
        'cogs', d.cogs_amount, 'loss', d.loss_amount, 'notes', d.notes, 'invoice_id', d.invoice_id, 'invoice_number', i.number, 'receipt_note_id', d.receipt_note_id, 'entry_id', d.journal_entry_id,
        'created_at', d.created_at, 'created_by', (select u.full_name from public.profiles u where u.user_id = d.created_by), 'cancel_date', d.cancel_date, 'cancel_reason', d.cancel_reason,
        'cancelled_by', (select u.full_name from public.profiles u where u.user_id = d.cancelled_by), 'reversal_entry_id', d.reversal_entry_id, 'adjust_entry_id', d.adjust_entry_id, 'requests', jsonb_build_array(d.client_request_id, d.cancel_request_id),
        'replaces', (select jsonb_build_object('id', o.id, 'number', o.number) from private.expense_distributions o where o.company_id = d.company_id and o.id = d.replaces_id),
        'replaced_by', (select jsonb_build_object('id', o.id, 'number', o.number) from private.expense_distributions o where o.company_id = d.company_id and o.replaces_id = d.id), 'sources', s.rows)
         else jsonb_build_object('number', d.number, 'status', d.status, 'hidden', true) end || case when v_k = 'entry_id' then jsonb_build_object('entry_amount', s.entry_amount) else '{}'::jsonb end order by d.created_at desc), '[]'::jsonb) into v_rows
    from private.expense_distributions d join public.purchase_invoices i on i.company_id = d.company_id and i.id = d.invoice_id
   cross join lateral (
     select sum(s.amount_base) filter (where s.entry_id = v_id) as entry_amount, jsonb_agg(jsonb_build_object('line_no', s.line_no, 'amount', s.amount_base,
        'shares', (select coalesce(jsonb_agg(jsonb_build_object('invoice_line_id', h.invoice_line_id, 'amount', h.amount)), '[]'::jsonb) from private.expense_distribution_shares h where h.company_id = s.company_id and h.source_id = s.id))
        || case when private.can_access_branch(p_company_id, l.branch_id) then jsonb_build_object('journal_line_id', s.journal_line_id, 'entry_id', s.entry_id, 'number', e.number, 'date', e.entry_date, 'source_type', e.source_type,
        'source_id', e.source_id, 'account_id', a.id, 'code', a.code, 'name_ar', a.name_ar, 'name_en', a.name_en, 'description', e.description, 'basis', s.basis, 'debit', trim_scale(l.debit), 'tax', private.expense_entry_tax(p_company_id, s.entry_id, l.branch_id),
        'remaining', (select trim_scale(l.debit - coalesce(sum(o.amount_base), 0)) from private.expense_distribution_sources o join private.expense_distributions z on z.company_id = o.company_id and z.id = o.distribution_id
        where o.company_id = s.company_id and o.journal_line_id = l.id and z.status = 'posted'))
        else '{"hidden": true}'::jsonb end order by s.line_no) as rows
       from private.expense_distribution_sources s join public.journal_lines l on l.id = s.journal_line_id join public.journal_entries e on e.company_id = s.company_id and e.id = s.entry_id
       join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where s.company_id = d.company_id and s.distribution_id = d.id) s
   where d.company_id = p_company_id and case v_k when 'invoice_id' then d.invoice_id = v_id when 'distribution_id' then d.id = v_id else s.entry_amount is not null end;
  return jsonb_build_object('rows', v_rows) || case when v_k = 'entry_id' then (
    select jsonb_build_object('entry', jsonb_build_object('amount', coalesce(sum(q.debit), 0), 'distributed', coalesce(sum(q.used), 0), 'remaining', coalesce(sum(q.debit - q.used), 0)))
      from (select l.debit, (select coalesce(sum(s.amount_base), 0) from private.expense_distribution_sources s join private.expense_distributions d on d.company_id = s.company_id and d.id = s.distribution_id
        where s.company_id = l.company_id and s.journal_line_id = l.id and d.status = 'posted') as used
        from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
        where l.company_id = p_company_id and l.entry_id = v_id and l.debit > 0 and a.import_basis is not null and private.can_access_branch(p_company_id, l.branch_id)) q) else '{}'::jsonb end;
end $$;
revoke execute on function public.expense_distributions_read(uuid, jsonb) from public, anon;
grant execute on function public.expense_distributions_read(uuid, jsonb) to authenticated;

-- ================================================================ public.report_unallocated_import_expenses
-- All of it as of date_to, today without it: a distribution counts from its day until the day it was cancelled, an expense until the day it was reversed. net = the movement of the
-- accounts in the span, year-closing entries left out; remaining = the open part of the expenses dated in it; other = the rest.
create function public.report_unallocated_import_expenses(p_company_id uuid, p_filters jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  f jsonb := jsonb_strip_nulls(case when jsonb_typeof(p_filters) = 'object' then p_filters end);
  v_errors jsonb;
  v_from date;
  v_to date;
  v_like text;
  v_branches uuid[];
  v_all boolean;
  v_out jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if not private.has_permission(p_company_id, 'purchases.invoice.post') then
    perform private.authorize(p_company_id, 'accounting.period.close', null, false);
  end if;
  select jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) order by q.k) into v_errors from (
    select 'filters' as k, 'invalid' as c where f is null
    union all select k, case when k in ('date_from', 'date_to', 'account_id', 'search', 'order', 'limit', 'offset') then 'invalid' else 'unknown' end from jsonb_each(f) e(k, v)
     where case when k in ('date_from', 'date_to') then jsonb_typeof(v) <> 'string' or v #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or not pg_input_is_valid(v #>> '{}', 'date')
        when k = 'account_id' then jsonb_typeof(v) <> 'string' or not pg_input_is_valid(v #>> '{}', 'uuid') when k = 'search' then jsonb_typeof(v) <> 'string' or char_length(v #>> '{}') > 100
        when k = 'order' then v not in ('"newest"', '"oldest"') when k = 'limit' then v #>> '{}' !~ '^[0-9]{1,3}$' or (v #>> '{}')::int not between 1 and 200 when k = 'offset' then v #>> '{}' !~ '^[0-9]{1,7}$' else true end) q;
  if v_errors is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_from := (f ->> 'date_from')::date;
  v_to := coalesce((f ->> 'date_to')::date, (select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date from public.companies c where c.id = p_company_id));
  v_like := '%' || replace(replace(replace(btrim(f ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  select coalesce(array_agg(b.id) filter (where private.can_access_branch(p_company_id, b.id)), '{}'), bool_and(private.can_access_branch(p_company_id, b.id)) into v_branches, v_all from public.branches b where b.company_id = p_company_id;
  with l as materialized (
    select l.id, l.debit, l.credit, l.entry_date, l.entry_id, l.account_id, l.branch_id, l.currency, l.amount_currency, e.number, e.description, e.source_type, e.source_id, a.code, a.name_ar, a.name_en, a.import_basis
      from public.accounts a join public.journal_lines l on l.company_id = a.company_id and l.account_id = a.id join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where a.company_id = p_company_id and a.import_basis is not null and (f ->> 'account_id' is null or a.id = (f ->> 'account_id')::uuid)
       and l.entry_date <= v_to and l.branch_id = any (v_branches) and e.source_type <> 'year_close'),
  used as (select s.journal_line_id, sum(s.amount_base) as used from private.expense_distribution_sources s join private.expense_distributions d on d.company_id = s.company_id and d.id = s.distribution_id
        where s.company_id = p_company_id and d.distribution_date <= v_to and (d.cancel_date is null or d.cancel_date > v_to) group by 1),
  held as (select q.account_id, q.branch_id, q.b + least((select min(z.s) from (select sum(sum(x.debit - x.credit)) over (order by x.entry_date) as s from public.journal_lines x       -- as the post: that day and later
         where f ->> 'date_to' is null and x.company_id = p_company_id and x.account_id = q.account_id and x.branch_id = q.branch_id and x.entry_date > v_to
           and x.entry_id <> all (array(select y.id from public.journal_entries y where y.company_id = p_company_id and y.source_type = 'year_close' and y.status = 'posted')) group by x.entry_date) z), 0) as b
        from (select l.account_id, l.branch_id, sum(l.debit - l.credit) as b from l group by 1, 2) q),
  o as (select l.*, coalesce(u.used, 0) as used, l.debit - coalesce(u.used, 0) as remaining,
        v_like is null or l.number ilike v_like or l.description ilike v_like or l.code like v_like or l.name_ar ilike v_like or l.name_en ilike v_like as hit
          from l left join used u on u.journal_line_id = l.id
         where l.debit > coalesce(u.used, 0) and l.source_type in ('manual', 'voucher') and (v_from is null or l.entry_date >= v_from)
        and not exists (select 1 from public.journal_entries x where x.company_id = p_company_id and x.reversal_of = l.entry_id and x.entry_date <= v_to)),
  t as (select count(*) as n, count(*) filter (where o.hit) as found, coalesce(sum(o.remaining), 0) as remaining, (select coalesce(sum(l.debit - l.credit), 0) from l where v_from is null or l.entry_date >= v_from) as net from o),
  page as (select o.*, row_number() over (order by case when f ->> 'order' = 'oldest' then o.entry_date end, o.entry_date desc, o.number desc, o.id) as rn from o where o.hit
        order by rn limit coalesce((f ->> 'limit')::int, 50) offset coalesce((f ->> 'offset')::int, 0))
  select jsonb_build_object('count', t.n, 'found', t.found, 'remaining', trim_scale(t.remaining), 'other', trim_scale(t.net - t.remaining), 'net', trim_scale(t.net), 'date_from', v_from, 'date_to', v_to, 'all_branches', coalesce(v_all, true),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('journal_line_id', g.id, 'entry_id', g.entry_id, 'number', g.number, 'date', g.entry_date, 'source_type', g.source_type, 'source_id', g.source_id, 'account_id', g.account_id,
        'code', g.code, 'name_ar', g.name_ar, 'name_en', g.name_en, 'basis', g.import_basis, 'branch_id', g.branch_id, 'branch', b.name_ar, 'description', g.description, 'currency', g.currency,
        'amount_currency', trim_scale(g.amount_currency), 'amount', trim_scale(g.debit), 'distributed', g.used, 'remaining', trim_scale(g.remaining), 'available', trim_scale(greatest(least(g.remaining, h.b), 0)),
        'tax', private.expense_entry_tax(p_company_id, g.entry_id, g.branch_id)) order by g.rn), '[]'::jsonb)
        from page g join public.branches b on b.company_id = p_company_id and b.id = g.branch_id join held h on h.account_id = g.account_id and h.branch_id = g.branch_id)) into v_out from t;
  return v_out;
end $$;
revoke execute on function public.report_unallocated_import_expenses(uuid, jsonb) from public, anon;
grant execute on function public.report_unallocated_import_expenses(uuid, jsonb) to authenticated;
