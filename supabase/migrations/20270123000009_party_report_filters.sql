-- T009 PR A, 9: the reports filter by the parties' new fields (فلاتر التقارير).
-- Marks as 20270123000002: a copied body without its /*T9-A>*/ ... /*<T9-A*/ parts is its latest earlier one.
--
-- New optional keys in p_filters; none sent = the figures of before, none changed. The totals follow the filter.
--   report_ar_aging           city (the whole name, whatever the case), category_id
--   report_ap_aging           supplier_kind ('local' | 'imported'), country (ISO code), category_id
--   report_purchases_summary  the same three, on the invoices and returns of those suppliers
--   report_sales_summary      customer_category_id ('category' is already a grouping by item category there)
-- A value of the wrong shape: VALIDATION_FAILED {field, code:'invalid'}; a category that is not the company's matches nobody.
-- Redefined (same signatures, volatility, security, settings and grants): the four reports.
set local lock_timeout = '5s';

-- ================================================================ public.report_ar_aging (latest earlier body: 20270113000018_sales_ar_aging_perf.sql)
create or replace function public.report_ar_aging(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzaging$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_cust uuid;
  v_limit int := 1000;
  v_scope uuid[];
  v_nall int;
  v_today date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
  v_tot boolean := false;   -- S6: totals_only
/*T9-A>*/  v_city text; v_cat uuid;/*<T9-A*/
begin
  v_member := private.authorize(p_company_id, 'sales.customers.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k not in ('branch_ids', 'customer_id', 'limit', 'totals_only'/*T9-A>*/, 'city', 'category_id'/*<T9-A*/) then   -- S6: + totals_only
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'customer_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'customer_id') <> 'string' or (v_f ->> 'customer_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
    else
      v_cust := (v_f ->> 'customer_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
       or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 5000 then
      v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  -- S6: totals_only (boolean; null = absent): the totals without the rows (the dashboard's call). A customer's items need rows: refused with customer_id.
  if coalesce(jsonb_typeof(v_f -> 'totals_only'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'totals_only') <> 'boolean'
       or ((v_f -> 'totals_only') = 'true'::jsonb and coalesce(jsonb_typeof(v_f -> 'customer_id'), 'null') <> 'null') then
      v_errors := v_errors || jsonb_build_object('field', 'totals_only', 'code', 'invalid');
    else
      v_tot := (v_f -> 'totals_only') = 'true'::jsonb;
    end if;
  end if;
/*T9-A>*/  if coalesce(jsonb_typeof(v_f -> 'category_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'category_id') <> 'string' or (v_f ->> 'category_id') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    else
      v_cat := (v_f ->> 'category_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'city'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'city') <> 'string' or char_length(v_f ->> 'city') > 100 then
      v_errors := v_errors || jsonb_build_object('field', 'city', 'code', 'invalid');
    else
      v_city := nullif(lower(private.trim_ws(v_f ->> 'city')), '');
    end if;
  end if;/*<T9-A*/
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  -- the caller's branches of this company, then the requested ones inside them (the accounting reports' rule)
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;

  -- ONE pass over the open items of every customer (private.customer_open_items, the rule check_credit reads too); null = every branch
  with cust as (
    select c.id, c.code, c.name, c.currency
      from public.customers c
     where c.company_id = p_company_id and (v_cust is null or c.id = v_cust)
/*T9-A>*/       and (v_city is null or lower(c.city) = v_city) and (v_cat is null or c.category_id = v_cat)/*<T9-A*/
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope)))),
  it as (
    select o.customer_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.branch_id, o.amount, o.owed,
           -- O38: a non-invoice debit without a due date (null payment terms) is never overdue, as check_credit says
           case when o.kind = 'debit' and o.due_date is null then 0 else v_today - coalesce(o.due_date, o.doc_date) end as dpd
      from private.customer_open_items(p_company_id, v_cust, case when cardinality(v_scope) = v_nall then null else v_scope end) o),
  -- S6: the items are summed per customer FIRST, then joined to the customers (two customer-sized sets, one hash join; was: customers x items)
  itc as not materialized (
    select t.customer_id,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit' and t.dpd > 90), 0) as b4,
           coalesce(sum(t.owed) filter (where t.kind <> 'credit'), 0) as owed,
           coalesce(sum(t.owed) filter (where t.kind = 'credit'), 0) as credit
      from it t
     group by t.customer_id),
  agg as (
    select cu.id, cu.code, cu.name, cu.currency, x.nd, x.b1, x.b2, x.b3, x.b4, x.owed, x.credit
      from cust cu join itc x on x.customer_id = cu.id),
  fin as (
    select agg.*, agg.b1 + agg.b2 + agg.b3 + agg.b4 as overdue, row_number() over (order by agg.code collate "C", agg.id) as rn
      from agg where agg.owed > 0 or agg.credit > 0)
  -- S6: totals_only builds no row (the CASE leaves the rows' subquery unexecuted)
  select case when v_tot then '[]'::jsonb else (select coalesce(jsonb_agg(jsonb_build_object('customer_id', f.id, 'code', f.code, 'name', f.name, 'currency', f.currency,
                                                       'balance', f.owed - f.credit, 'not_due', f.nd, 'd0_30', f.b1, 'd31_60', f.b2, 'd61_90', f.b3,
                                                       'd90_plus', f.b4, 'overdue', f.overdue, 'credit', f.credit)
                                    || case when v_cust is null then '{}'::jsonb else jsonb_build_object('items', (
                                         select coalesce(jsonb_agg(jsonb_build_object(
                                                  'kind', t.kind, 'invoice_id', case when t.kind = 'invoice' then t.doc_id end, 'number', si.number,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed,
                                                  -- N6: the key a receipt allocation names, the debt's origin, and what may still be allocated to it
                                                  'debit_id', case when t.kind = 'debit' then t.doc_id end,
                                                  'source_type', case when t.kind = 'invoice' then 'sales_invoice' else je.source_type end,
                                                  'entry_number', je.number, 'reference', ol.reference, 'currency', f.currency,
                                                  'original', case when t.kind = 'invoice' then si.balance_due else t.amount end,
                                                  'open', case when t.kind = 'invoice'
                                                               then greatest(si.balance_due - private.document_allocated(p_company_id, 'sales_invoice', t.doc_id), 0)
                                                               else coalesce(w.owed, 0) end)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.sales_invoices si on t.kind = 'invoice' and si.company_id = p_company_id and si.id = t.doc_id
                                           left join public.journal_lines jl on t.kind = 'debit' and jl.company_id = p_company_id and jl.id = t.doc_id
                                           left join public.journal_entries je on je.company_id = p_company_id and je.id = jl.entry_id
                                           left join public.customer_opening_lines ol on je.source_type = 'customer_opening' and ol.company_id = p_company_id
                                                                                     and ol.opening_id = je.source_id and ol.line_no = jl.line_no
                                           -- fix round 1: a debit may be named up to what it still owes company-wide (the bound customer_receipt_post checks)
                                           left join private.customer_open_items(p_company_id, f.id) w on t.kind = 'debit' and w.kind = 'debit' and w.doc_id = t.doc_id
                                          where t.customer_id = f.id and t.kind <> 'credit' and t.owed > 0)) end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_limit) end,
         case when v_tot then false else (select count(*) > v_limit from fin) end,
         (select coalesce(jsonb_agg(t.j order by t.currency), '[]'::jsonb) from (
            select f.currency, jsonb_build_object('currency', f.currency, 'customers', count(*), 'balance', sum(f.owed - f.credit), 'not_due', sum(f.nd),
                                                  'd0_30', sum(f.b1), 'd31_60', sum(f.b2), 'd61_90', sum(f.b3), 'd90_plus', sum(f.b4),
                                                  'overdue', sum(f.overdue), 'credit', sum(f.credit)) as j
              from fin f group by f.currency) t)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('as_of', v_today, 'branch_scoped', cardinality(v_scope) < v_nall, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzaging$;

-- ================================================================ public.report_ap_aging (latest earlier body: 20270120000006_pur_payments_reports.sql)
create or replace function public.report_ap_aging(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzapag$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_sup uuid;
  v_limit int := 1000;
  v_scope uuid[];
  v_nall int;
  v_today date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
  v_tot boolean := false;
  v_profit boolean;
/*T9-A>*/  v_skind text; v_country text; v_cat uuid;/*<T9-A*/
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- who reads it (E): purchases.payment.post or purchases.suppliers.manage, AND inventory.cost.view (q8: what the company owes for purchases
  -- is cost; supplier_statement's rule); the totals (and totals_only) also need reports.profit.view
  if not (private.has_permission(p_company_id, 'purchases.payment.post') or private.has_permission(p_company_id, 'purchases.suppliers.manage')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'purchases.payment.post')::text;
  end if;
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'inventory.cost.view')::text;
  end if;
  v_profit := private.has_permission(p_company_id, 'reports.profit.view');
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k not in ('branch_ids', 'supplier_id', 'limit', 'totals_only'/*T9-A>*/, 'supplier_kind', 'country', 'category_id'/*<T9-A*/) then
      v_errors := v_errors || jsonb_build_object('field', 'filters', 'code', 'unknown_key', 'key', v_k);
    end if;
  end loop;
  if coalesce(jsonb_typeof(v_f -> 'branch_ids'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'branch_ids') <> 'array' or jsonb_array_length(v_f -> 'branch_ids') > 500
       or exists (select 1 from jsonb_array_elements(v_f -> 'branch_ids') e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ c_uuid) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    else
      select coalesce(array_agg((e #>> '{}')::uuid), '{}'::uuid[]) into v_req from jsonb_array_elements(v_f -> 'branch_ids') e;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'supplier_id') <> 'string' or (v_f ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup := (v_f ->> 'supplier_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
       or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 5000 then
      v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'totals_only'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'totals_only') <> 'boolean'
       or ((v_f -> 'totals_only') = 'true'::jsonb and coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null') then
      v_errors := v_errors || jsonb_build_object('field', 'totals_only', 'code', 'invalid');
    else
      v_tot := (v_f -> 'totals_only') = 'true'::jsonb;
    end if;
  end if;
/*T9-A>*/  if coalesce(jsonb_typeof(v_f -> 'category_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'category_id') <> 'string' or (v_f ->> 'category_id') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    else
      v_cat := (v_f ->> 'category_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_kind'), 'null') <> 'null' then
    if (v_f -> 'supplier_kind') not in ('"local"'::jsonb, '"imported"'::jsonb) then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_kind', 'code', 'invalid');
    else
      v_skind := v_f ->> 'supplier_kind';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'country'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'country') <> 'string' or (v_f ->> 'country') !~ '^[A-Z]{2}$' then
      v_errors := v_errors || jsonb_build_object('field', 'country', 'code', 'invalid');
    else
      v_country := v_f ->> 'country';
    end if;
  end if;/*<T9-A*/
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_tot and not v_profit then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'reports.profit.view')::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  -- the caller's branches of this company, then the requested ones inside them (the accounting reports' rule)
  select coalesce(array_agg(b.id), '{}'::uuid[]) into v_scope
    from public.branches b
    join public.company_members m on m.id = v_member and m.company_id = p_company_id
   where b.company_id = p_company_id
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = m.id and mb.branch_id = b.id));
  if v_req is not null and cardinality(v_req) > 0 then
    v_scope := array(select s from unnest(v_scope) s where s = any (v_req));
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;

  -- ONE pass over the open items of every supplier (private.supplier_open_items; null = every branch). Suppliers are company-wide.
  with it as (
    select o.supplier_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.branch_id, o.amount, o.owed,
           -- a credit line without a due date (null payment terms) is never overdue (the O38 mirror); an invoice without one is due on its date
           case when o.kind = 'credit' and o.due_date is null then 0 else v_today - coalesce(o.due_date, o.doc_date) end as dpd
      from private.supplier_open_items(p_company_id, v_sup, case when cardinality(v_scope) = v_nall then null else v_scope end) o),
  itc as not materialized (
    select t.supplier_id,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd > 90), 0) as b4,
           -- due within 7 days, overdue included (the dashboard's payables_due_7d); a credit line without a due date never falls due
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd >= -7 and not (t.kind = 'credit' and t.due_date is null)), 0) as d7,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance'), 0) as owed,
           coalesce(sum(t.owed) filter (where t.kind = 'advance'), 0) as adv
      from it t
     group by t.supplier_id),
  agg as (
    select s.id, s.code, s.name, s.currency, x.nd, x.b1, x.b2, x.b3, x.b4, x.d7, x.owed, x.adv
      from public.suppliers s join itc x on x.supplier_id = s.id
     where s.company_id = p_company_id/*T9-A>*/
       and (v_skind is null or s.supplier_kind = v_skind) and (v_country is null or s.country = v_country) and (v_cat is null or s.category_id = v_cat)/*<T9-A*/),
  fin as (
    select agg.*, agg.b1 + agg.b2 + agg.b3 + agg.b4 as overdue, row_number() over (order by agg.code collate "C", agg.id) as rn
      from agg where agg.owed > 0 or agg.adv > 0)
  select case when v_tot then '[]'::jsonb else (select coalesce(jsonb_agg(jsonb_build_object('supplier_id', f.id, 'code', f.code, 'name', f.name, 'currency', f.currency,
                                                       'balance', f.owed - f.adv, 'not_due', f.nd, 'd0_30', f.b1, 'd31_60', f.b2, 'd61_90', f.b3,
                                                       'd90_plus', f.b4, 'overdue', f.overdue, 'due_7d', f.d7, 'advance', f.adv)
                                    || case when v_sup is null then '{}'::jsonb else jsonb_build_object('items', (
                                         select coalesce(jsonb_agg(jsonb_build_object(
                                                  'kind', t.kind, 'invoice_id', case when t.kind = 'invoice' then t.doc_id end,
                                                  'credit_id', case when t.kind = 'credit' then t.doc_id end,
                                                  'number', pi.number, 'supplier_invoice_no', pi.supplier_invoice_no,
                                                  'source_type', case when t.kind = 'invoice' then 'purchase_invoice' else je.source_type end,
                                                  'entry_number', je.number, 'reference', ol.reference, 'currency', f.currency,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed,
                                                  'original', case when t.kind = 'invoice' then pi.balance_due else t.amount end,
                                                  -- what a payment may still name: an invoice up to what is not yet allocated, a credit line up to what it owes
                                                  'open', case when t.kind = 'invoice'
                                                               then greatest(pi.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', t.doc_id), 0)
                                                               else coalesce(w.owed, 0) end)
                                                  order by t.due_date nulls last, t.doc_date, t.doc_id), '[]'::jsonb)
                                           from it t
                                           left join public.purchase_invoices pi on t.kind = 'invoice' and pi.company_id = p_company_id and pi.id = t.doc_id
                                           left join public.journal_lines jl on t.kind = 'credit' and jl.company_id = p_company_id and jl.id = t.doc_id
                                           left join public.journal_entries je on je.company_id = p_company_id and je.id = jl.entry_id
                                           left join public.supplier_opening_lines ol on je.source_type = 'supplier_opening' and ol.company_id = p_company_id
                                                                                     and ol.opening_id = je.source_id and ol.line_no = jl.line_no
                                           left join private.supplier_open_items(p_company_id, f.id) w on t.kind = 'credit' and w.kind = 'credit' and w.doc_id = t.doc_id
                                          where t.supplier_id = f.id and t.kind <> 'advance' and t.owed > 0)) end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_limit) end,
         case when v_tot then false else (select count(*) > v_limit from fin) end,
         (select coalesce(jsonb_agg(t.j order by t.currency), '[]'::jsonb) from (
            select f.currency, jsonb_build_object('currency', f.currency, 'suppliers', count(*), 'balance', sum(f.owed - f.adv), 'not_due', sum(f.nd),
                                                  'd0_30', sum(f.b1), 'd31_60', sum(f.b2), 'd61_90', sum(f.b3), 'd90_plus', sum(f.b4),
                                                  'overdue', sum(f.overdue), 'due_7d', sum(f.d7), 'advance', sum(f.adv)) as j
              from fin f group by f.currency) t)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('as_of', v_today, 'branch_scoped', cardinality(v_scope) < v_nall, 'rows', v_rows, 'truncated', v_trunc)
         || case when v_profit then jsonb_build_object('totals', v_totals) else '{}'::jsonb end;
end $mzapag$;

-- ================================================================ public.report_purchases_summary (latest earlier body: 20270120000006_pur_payments_reports.sql)
create or replace function public.report_purchases_summary(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzpsum$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_group text := 'day';
  v_sup uuid;
/*T9-A>*/  v_skind text; v_country text; v_cat uuid;/*<T9-A*/
  v_a record;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  -- every figure of a purchase document is cost (q8): inventory.cost.view, read-only
  v_member := private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'group_by'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'group_by') <> 'string' or (v_f ->> 'group_by') not in ('supplier', 'item', 'day') then
      v_errors := v_errors || jsonb_build_object('field', 'group_by', 'code', 'invalid');
    else
      v_group := v_f ->> 'group_by';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'supplier_id') <> 'string' or (v_f ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup := (v_f ->> 'supplier_id')::uuid;
    end if;
  end if;
/*T9-A>*/  if coalesce(jsonb_typeof(v_f -> 'category_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'category_id') <> 'string' or (v_f ->> 'category_id') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      v_errors := v_errors || jsonb_build_object('field', 'category_id', 'code', 'invalid');
    else
      v_cat := (v_f ->> 'category_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'supplier_kind'), 'null') <> 'null' then
    if (v_f -> 'supplier_kind') not in ('"local"'::jsonb, '"imported"'::jsonb) then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_kind', 'code', 'invalid');
    else
      v_skind := v_f ->> 'supplier_kind';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'country'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'country') <> 'string' or (v_f ->> 'country') !~ '^[A-Z]{2}$' then
      v_errors := v_errors || jsonb_build_object('field', 'country', 'code', 'invalid');
    else
      v_country := v_f ->> 'country';
    end if;
  end if;/*<T9-A*/
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- the other keys (branch_ids, from, to, limit; an unknown key, from > to) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'group_by' - 'supplier_id'/*T9-A>*/ - 'supplier_kind' - 'country' - 'category_id'/*<T9-A*/, 'purchases');

  with inv as (
    select i.id, i.branch_id, i.supplier_id, i.invoice_date as d, i.total_base as amt, i.exchange_rate as rate
      from public.purchase_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to and (v_sup is null or i.supplier_id = v_sup)/*T9-A>*/
       and ((v_skind is null and v_country is null and v_cat is null)
            or exists (select 1 from public.suppliers su where su.company_id = p_company_id and su.id = i.supplier_id
                          and (v_skind is null or su.supplier_kind = v_skind) and (v_country is null or su.country = v_country)
                          and (v_cat is null or su.category_id = v_cat)))/*<T9-A*/),
  ret as (
    select r.id, r.branch_id, r.supplier_id, r.return_date as d, r.total_base as amt, r.exchange_rate as rate
      from public.purchase_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches)
       and r.return_date between v_a.o_from and v_a.o_to and (v_sup is null or r.supplier_id = v_sup)/*T9-A>*/
       and ((v_skind is null and v_country is null and v_cat is null)
            or exists (select 1 from public.suppliers su where su.company_id = p_company_id and su.id = r.supplier_id
                          and (v_skind is null or su.supplier_kind = v_skind) and (v_country is null or su.country = v_country)
                          and (v_cat is null or su.category_id = v_cat)))/*<T9-A*/),
  -- one row per document (day / supplier) or per line (item: goods lines, line_total x the document's rate rounded per line, base quantity)
  src as (
    select case v_group when 'day' then x.d::text else x.supplier_id::text end as key, x.id as inv_id, x.amt as pur, 0::numeric as ret, null::numeric as qty
      from inv x where v_group <> 'item'
    union all
    select case v_group when 'day' then y.d::text else y.supplier_id::text end, null, 0, y.amt, null
      from ret y where v_group <> 'item'
    union all
    select l.item_id::text, x.id, private.round_money(l.line_total * x.rate), 0, l.base_qty
      from inv x join public.purchase_invoice_lines l on l.company_id = p_company_id and l.invoice_id = x.id
     where v_group = 'item'
    union all
    select l.item_id::text, null, 0, private.round_money(l.line_total * y.rate), -l.base_qty
      from ret y join public.purchase_return_lines l on l.company_id = p_company_id and l.return_id = y.id
     where v_group = 'item'),
  g as (
    select s.key, count(distinct s.inv_id) as invoices, sum(s.pur) as pur, sum(s.ret) as ret, sum(s.qty) as qty
      from src s group by s.key),
  lab as (
    select g.*,
           case v_group when 'day' then g.key
                        when 'supplier' then (select su.name from public.suppliers su where su.company_id = p_company_id and su.id = g.key::uuid)
                        else (select it.name_ar from public.items it where it.company_id = p_company_id and it.id = g.key::uuid) end as label,
           case v_group when 'supplier' then (select su.code from public.suppliers su where su.company_id = p_company_id and su.id = g.key::uuid)
                        when 'item' then (select it.code from public.items it where it.company_id = p_company_id and it.id = g.key::uuid) end as code
      from g),
  fin as (
    select lab.*, row_number() over (order by case when v_group = 'day' then lab.key end,
                                              lab.pur - lab.ret desc, lab.label collate "C", lab.key) as rn
      from lab)
  select (select coalesce(jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'invoices', f.invoices, 'purchases', f.pur,
                                                       'returns', f.ret, 'net', f.pur - f.ret)
                                    || case when v_group = 'supplier' then jsonb_build_object('code', f.code)
                                            when v_group = 'item' then jsonb_build_object('code', f.code, 'qty', f.qty) else '{}'::jsonb end
                                    order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_a.o_limit),
         (select count(*) > v_a.o_limit from fin),
         -- the totals are the DOCUMENTS' (total_base) whatever the grouping: item rows count goods lines only (a price credit note has no line)
         jsonb_build_object('invoices', (select count(*) from inv), 'purchases', (select coalesce(sum(amt), 0) from inv),
                            'returns', (select coalesce(sum(amt), 0) from ret),
                            'net', (select coalesce(sum(amt), 0) from inv) - (select coalesce(sum(amt), 0) from ret))
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'group_by', v_group, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzpsum$;

-- ================================================================ public.report_sales_summary (latest earlier body: 20270112000007_sales_reports_dashboard.sql)
create or replace function public.report_sales_summary(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzsum$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
  v_totals jsonb;
/*T9-A>*/  v_f jsonb := p_filters;
  v_cat uuid;
  v_errors jsonb := '[]'::jsonb;/*<T9-A*/
begin
  v_member := private.authorize(p_company_id, null, null, false);
  if not (private.has_permission(p_company_id, 'sales.invoice.post') or private.has_permission(p_company_id, 'reports.profit.view')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
/*T9-A>*/  -- customer_category_id: the documents of the customers of one category (whatever the grouping, the totals too)
  if jsonb_typeof(v_f) = 'object' then
    if coalesce(jsonb_typeof(v_f -> 'customer_category_id'), 'null') <> 'null' then
      if jsonb_typeof(v_f -> 'customer_category_id') <> 'string' or (v_f ->> 'customer_category_id') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
        v_errors := v_errors || jsonb_build_object('field', 'customer_category_id', 'code', 'invalid');
      else
        v_cat := (v_f ->> 'customer_category_id')::uuid;
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_f := v_f - 'customer_category_id';
  end if;/*<T9-A*/
  select * into v_a from private.sales_report_args(p_company_id, /*T9-A was "v_member, p_filters, 'sum'"*/v_member, v_f, 'sum'/*<T9-A*/);

  with inv as (
    select i.* from public.sales_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to/*T9-A>*/
       and (v_cat is null or exists (select 1 from public.customers cu where cu.company_id = p_company_id and cu.id = i.customer_id and cu.category_id = v_cat))/*<T9-A*/),
  ret as (
    select r.* from public.sales_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_a.o_from and v_a.o_to/*T9-A>*/
       and (v_cat is null or exists (select 1 from public.customers cu where cu.company_id = p_company_id and cu.id = r.customer_id and cu.category_id = v_cat))/*<T9-A*/),
  -- one fact per (group key, document): kind 's' (sale) or 'r' (return), amount (SDG), qty (base units; item and category only)
  f as (
    select inv.invoice_date::text as k, inv.invoice_date::text as lbl, null::text as code, 's' as kind, inv.id as doc, inv.total_base as amt, null::numeric as q
      from inv where v_a.o_group = 'day'
    union all
    select ret.return_date::text, ret.return_date::text, null, 'r', ret.id, ret.total_base, null from ret where v_a.o_group = 'day'
    union all
    select b.id::text, b.name_ar, null, 's', inv.id, inv.total_base, null
      from inv join public.branches b on b.company_id = inv.company_id and b.id = inv.branch_id where v_a.o_group = 'branch'
    union all
    select b.id::text, b.name_ar, null, 'r', ret.id, ret.total_base, null
      from ret join public.branches b on b.company_id = ret.company_id and b.id = ret.branch_id where v_a.o_group = 'branch'
    union all
    select cu.id::text, cu.name, cu.code, 's', inv.id, inv.total_base, null
      from inv join public.customers cu on cu.company_id = inv.company_id and cu.id = inv.customer_id where v_a.o_group = 'customer'
    union all
    select cu.id::text, cu.name, cu.code, 'r', ret.id, ret.total_base, null
      from ret join public.customers cu on cu.company_id = ret.company_id and cu.id = ret.customer_id where v_a.o_group = 'customer'
    union all
    select x.uid::text, coalesce(p.full_name, ''), null, 's', x.id, x.total_base, null
      from (select inv.id, inv.total_base,
                   coalesce((select m.user_id from public.company_members m where m.company_id = inv.company_id and m.id = inv.cashier_member_id),
                            inv.posted_by) as uid
              from inv) x
      left join public.profiles p on p.user_id = x.uid
     where v_a.o_group = 'cashier'
    union all
    select ret.created_by::text, coalesce(p.full_name, ''), null, 'r', ret.id, ret.total_base, null
      from ret left join public.profiles p on p.user_id = ret.created_by where v_a.o_group = 'cashier'
    union all
    select it.id::text, it.name_ar, it.code, 's', inv.id, round(l.line_total * inv.exchange_rate, 2), l.base_qty
      from inv join public.sales_invoice_lines l on l.company_id = inv.company_id and l.invoice_id = inv.id
      join public.items it on it.company_id = l.company_id and it.id = l.item_id
     where v_a.o_group = 'item'
    union all
    select it.id::text, it.name_ar, it.code, 'r', ret.id, round(l.line_total * ret.exchange_rate, 2), l.base_qty
      from ret join public.sales_return_lines l on l.company_id = ret.company_id and l.return_id = ret.id
      join public.items it on it.company_id = l.company_id and it.id = l.item_id
     where v_a.o_group = 'item'
    union all
    select coalesce(ca.id::text, 'none'), coalesce(ca.name_ar, ''), null, 's', inv.id, round(l.line_total * inv.exchange_rate, 2), l.base_qty
      from inv join public.sales_invoice_lines l on l.company_id = inv.company_id and l.invoice_id = inv.id
      join public.items it on it.company_id = l.company_id and it.id = l.item_id
      left join public.item_categories ca on ca.company_id = it.company_id and ca.id = it.category_id
     where v_a.o_group = 'category'
    union all
    select coalesce(ca.id::text, 'none'), coalesce(ca.name_ar, ''), null, 'r', ret.id, round(l.line_total * ret.exchange_rate, 2), l.base_qty
      from ret join public.sales_return_lines l on l.company_id = ret.company_id and l.return_id = ret.id
      join public.items it on it.company_id = l.company_id and it.id = l.item_id
      left join public.item_categories ca on ca.company_id = it.company_id and ca.id = it.category_id
     where v_a.o_group = 'category'
    union all
    select p.method, p.method, null, 's', inv.id, p.amount_base - p.change_amount, null
      from inv join public.document_payments p on p.company_id = inv.company_id and p.document_type = 'sales_invoice' and p.document_id = inv.id
     where v_a.o_group = 'payment_method'
    union all
    select p.method, p.method, null, 'r', ret.id, p.amount_base - p.change_amount, null
      from ret join public.document_payments p on p.company_id = ret.company_id and p.document_type = 'sales_return' and p.document_id = ret.id
     where v_a.o_group = 'payment_method'),
  g as (
    select f.k, min(f.lbl) as lbl, min(f.code) as code,
           count(distinct f.doc) filter (where f.kind = 's') as n,
           coalesce(sum(f.amt) filter (where f.kind = 's'), 0) as s,
           coalesce(sum(f.amt) filter (where f.kind = 'r'), 0) as r,
           coalesce(sum(f.q) filter (where f.kind = 's'), 0) - coalesce(sum(f.q) filter (where f.kind = 'r'), 0) as q
      from f group by f.k),
  o as (
    select g.*, row_number() over (order by case when v_a.o_group = 'day' then g.k end, g.s - g.r desc, g.k) as rn from g)
  select coalesce(jsonb_agg(jsonb_build_object('key', o.k, 'label', o.lbl, 'invoices', o.n, 'sales', o.s, 'returns', o.r, 'net', o.s - o.r)
                            || case when v_a.o_group = 'item' then jsonb_build_object('code', o.code, 'qty', o.q)
                                    when v_a.o_group = 'category' then jsonb_build_object('qty', o.q)
                                    when v_a.o_group = 'customer' then jsonb_build_object('code', o.code)
                                    else '{}'::jsonb end
                            order by o.rn) filter (where o.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit
    into v_rows, v_trunc
    from o;

  select jsonb_build_object(
           'invoices', (select count(*) from public.sales_invoices i
                         where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
                           and i.invoice_date between v_a.o_from and v_a.o_to/*T9-A>*/
       and (v_cat is null or exists (select 1 from public.customers cu where cu.company_id = p_company_id and cu.id = i.customer_id and cu.category_id = v_cat))/*<T9-A*/),
           'sales', s.s, 'returns', r.r, 'net', s.s - r.r)
    into v_totals
    from (select coalesce(sum(i.total_base), 0) as s from public.sales_invoices i
           where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
             and i.invoice_date between v_a.o_from and v_a.o_to/*T9-A>*/
       and (v_cat is null or exists (select 1 from public.customers cu where cu.company_id = p_company_id and cu.id = i.customer_id and cu.category_id = v_cat))/*<T9-A*/) s,
         (select coalesce(sum(r.total_base), 0) as r from public.sales_returns r
           where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_a.o_from and v_a.o_to/*T9-A>*/
       and (v_cat is null or exists (select 1 from public.customers cu where cu.company_id = p_company_id and cu.id = r.customer_id and cu.category_id = v_cat))/*<T9-A*/) r;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'group_by', v_a.o_group, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzsum$;
