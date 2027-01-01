-- T013 PR 4b, file 7: the age of what is owed and the bell: a supplier's bill is late as an invoice is, from its due date, else the day on his paper, else its own day; an opening balance
-- without a due date stays never late. The age report names the bill by its number and his. Without a bill nothing changes: safe alone.
set local lock_timeout = '5s';

-- ================================================================ public.report_ap_aging (latest earlier body: 20270123000021_supplier_invoice_date.sql)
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
/*T9-C>*/           -- the day it is due by the supplier's own date, when none is stored: due_date stays what a payment on account orders by (decision F)
           case when /*T13-4b was "ki.known_due_date is distinct from o.due_date then ki.known_due_date"*/coalesce(ki.known_due_date, kb.known_due_date) is distinct from o.due_date then coalesce(ki.known_due_date, kb.known_due_date)/*<T13-4b*/ end as eff,/*<T9-C*/
           -- a credit line without a due date (null payment terms) is never overdue (the O38 mirror); an invoice without one is due on its date
           case when o.kind = 'credit' and o.due_date is null/*T13-4b>*/ and kb.id is null/*<T13-4b*/ then 0 else v_today - coalesce(/*T9-C>*/ki.known_due_date, /*<T9-C*//*T13-4b>*/kb.known_due_date, /*<T13-4b*/o.due_date, o.doc_date) end as dpd/*T13-4b>*/, kb.id as bill, kb.number as bill_number, kb.reference as bill_ref/*<T13-4b*/
      from private.supplier_open_items(p_company_id, v_sup, case when cardinality(v_scope) = v_nall then null else v_scope end) o/*T9-C>*/
      left join public.purchase_invoices ki on o.kind = 'invoice' and ki.company_id = p_company_id and ki.id = o.doc_id/*<T9-C*//*T13-4b>*/
      left join public.journal_lines kl on o.kind = 'credit' and kl.company_id = p_company_id and kl.id = o.doc_id      -- a supplier's bill is late as an invoice is
      left join public.purchase_expenses kb on kb.company_id = p_company_id and kb.journal_entry_id = kl.entry_id/*<T13-4b*/),
  itc as not materialized (
    select t.supplier_id,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd <= 0), 0) as nd,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 1 and 30), 0) as b1,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 31 and 60), 0) as b2,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd between 61 and 90), 0) as b3,
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd > 90), 0) as b4,
           -- due within 7 days, overdue included (the dashboard's payables_due_7d); a credit line without a due date never falls due
           coalesce(sum(t.owed) filter (where t.kind <> 'advance' and t.dpd >= -7 and not (t.kind = 'credit' and t.due_date is null/*T13-4b>*/ and t.bill is null/*<T13-4b*/)), 0) as d7,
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
                                                  'number', /*T13-4b was "pi.number, 'supplier_invoice_no', pi.supplier_invoice_no"*/coalesce(pi.number, t.bill_number), 'supplier_invoice_no', coalesce(pi.supplier_invoice_no, t.bill_ref)/*<T13-4b*/,
                                                  'source_type', case when t.kind = 'invoice' then 'purchase_invoice' else je.source_type end,
                                                  'entry_number', je.number, 'reference', ol.reference, 'currency', f.currency,
                                                  'doc_date', t.doc_date, 'due_date', t.due_date, 'days_past_due', t.dpd, 'amount', t.amount, 'owed', t.owed,
                                                  'original', case when t.kind = 'invoice' then pi.balance_due else t.amount end,
                                                  -- what a payment may still name: an invoice up to what is not yet allocated, a credit line up to what it owes
                                                  'open', case when t.kind = 'invoice'
                                                               then greatest(pi.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', t.doc_id), 0)
                                                               else coalesce(w.owed, 0) end)/*T9-C>*/ || case when t.eff is null then '{}'::jsonb else jsonb_build_object('effective_due_date', t.eff) end/*<T9-C*/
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

-- ================================================================ public.alerts_counts (latest earlier body: 20270127000001_count_at_counting.sql)
create or replace function public.alerts_counts(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql volatile security definer set search_path = '' set statement_timeout = '10s'
as $mzalerts$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_role text;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_inv boolean;
  v_ar boolean;
  v_ap boolean;
  v_scope uuid[];
  v_nall int;
  v_arg uuid[];
  v_today date;
  v_a record;
  v_n int;
  v_out jsonb := jsonb_build_object('as_of', now());
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- D. the filters
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if v_k <> 'branch_ids' then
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
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- B. the rights: the caller's effective permissions (my_effective_permissions' source) and the reports' own tests
  select m.role into v_role from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  v_inv := exists (select 1
                     from (select rp.permission from public.role_permissions rp where rp.role_code = v_role
                           union
                           select o.permission from public.company_role_overrides o where o.company_id = p_company_id and o.role_code = v_role) p
                    where (p.permission like 'inventory.%' or p.permission = 'pos.use')
                      and private.role_grants(p_company_id, v_role, p.permission));
  v_ar := private.has_permission(p_company_id, 'sales.customers.view');
  v_ap := (private.has_permission(p_company_id, 'purchases.payment.post') or private.has_permission(p_company_id, 'purchases.suppliers.manage'))
          and private.has_permission(p_company_id, 'inventory.cost.view');

  -- low_stock, expiry: the inventory reports' scope (their own helper) and their statements, counted (stop at 1000, decision E)
  if v_inv then
    select * into v_a from private.inv_report_args(p_company_id, v_member,
      case when v_req is null then '{}'::jsonb else jsonb_build_object('branch_ids', to_jsonb(v_req)) end, 'low');

    select count(*)::int into v_n from (
      select 1
        from public.items i
        left join public.stock_balances sb on sb.company_id = i.company_id and sb.item_id = i.id and sb.warehouse_id = any (v_a.o_wh)
       where v_a.o_whole and i.company_id = p_company_id and i.is_active and i.kind = 'stock' and i.min_stock > 0
       group by i.id
      /*T12 was "having coalesce(sum(sb.qty), 0) < i.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = any (v_a.o_wh)) < i.min_stock/*<T12*/
      union all
      select 1
        from public.item_warehouse_settings s
        join public.items i on i.company_id = s.company_id and i.id = s.item_id
        join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
        left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
       where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
       group by i.id, w.id, s.min_stock
      /*T12 was "having coalesce(sum(sb.qty), 0) < s.min_stock"*/having coalesce(sum(sb.qty), 0) - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = i.id and sr.warehouse_id = w.id) < s.min_stock/*<T12*/
       limit 1000) x;
    v_out := v_out || jsonb_build_object('low_stock', v_n);

    select count(*)::int into v_n from (
      select 1
        from public.batches b
        join public.items i on i.company_id = b.company_id and i.id = b.item_id
        join public.stock_balances sb on sb.company_id = b.company_id and sb.item_id = b.item_id and sb.batch_id = b.id
        join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
       where b.company_id = p_company_id and b.expiry_date is not null
         and b.expiry_date <= v_a.o_today + i.expiry_alert_days
         and sb.warehouse_id = any (v_a.o_wh) and sb.qty > 0
       limit 1000) x;
    v_out := v_out || jsonb_build_object('expiry', v_n);
  end if;

/*T14>*/  -- count_late_sales: the posted counts that till sales made before the counting reached afterwards. The owner: all; a member: those he posted himself, in his branches.
  -- The key is there only when there are some; nobody else learns that there are any
  select count(distinct x.count_id)::int into v_n from private.stock_count_late(p_company_id) x
   where (v_role = 'owner' or x.posted_by = auth.uid()) and private.can_access_branch(p_company_id, x.branch_id)
     and (v_req is null or cardinality(v_req) = 0 or x.branch_id = any (v_req));
  if v_n > 0 then
    v_out := v_out || jsonb_build_object('count_late_sales', v_n);
  end if;
/*<T14*/
  if not (v_ar or v_ap) then
    return v_out;
  end if;

  -- C. the agings' scope: the caller's branches of this company, then the requested ones inside them; null = every branch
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
  v_arg := case when cardinality(v_scope) = v_nall then null else v_scope end;
  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;

  -- ar_overdue: report_ar_aging's customers (all branches, or one of the scope) with an overdue item
  if v_ar then
    select count(*)::int into v_n
      from (select o.customer_id
              from private.customer_open_items(p_company_id, null, v_arg) o
             where o.kind <> 'credit' and o.owed > 0
               and not (o.kind = 'debit' and o.due_date is null)              -- O38: never overdue
               and v_today - coalesce(o.due_date, o.doc_date) >= 1
             group by o.customer_id) x
      join public.customers c on c.company_id = p_company_id and c.id = x.customer_id
     where c.all_branches or exists (select 1 from public.customer_branches cb
                                      where cb.company_id = c.company_id and cb.customer_id = c.id and cb.branch_id = any (v_scope));
    v_out := v_out || jsonb_build_object('ar_overdue', v_n);
  end if;

  -- ap_overdue: report_ap_aging's suppliers (company-wide) with an overdue item
  if v_ap then
    select count(*)::int into v_n
      from (select o.supplier_id
              from private.supplier_open_items(p_company_id, null, v_arg) o/*T9-C>*/
              left join public.purchase_invoices ki on o.kind = 'invoice' and ki.company_id = p_company_id and ki.id = o.doc_id/*<T9-C*//*T13-4b>*/
              left join public.journal_lines kl on o.kind = 'credit' and kl.company_id = p_company_id and kl.id = o.doc_id      -- a supplier's bill is late as an invoice is
              left join public.purchase_expenses kb on kb.company_id = p_company_id and kb.journal_entry_id = kl.entry_id/*<T13-4b*/
             where o.kind <> 'advance' and o.owed > 0
               and not (o.kind = 'credit' and o.due_date is null/*T13-4b>*/ and kb.id is null/*<T13-4b*/)             -- a credit line without a due date never falls due
               and v_today - coalesce(/*T9-C>*/ki.known_due_date, /*<T9-C*//*T13-4b>*/kb.known_due_date, /*<T13-4b*/o.due_date, o.doc_date) >= 1
             group by o.supplier_id) x
      join public.suppliers s on s.company_id = p_company_id and s.id = x.supplier_id;
    v_out := v_out || jsonb_build_object('ap_overdue', v_n);
  end if;

  return v_out;
end $mzalerts$;
