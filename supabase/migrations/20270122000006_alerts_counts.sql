-- Mizan T7-D: the counts behind the in-app alerts bell (جرس التنبيهات). Plan T007 Task 11 (the bell itself is Task 12, no migration).
-- Numbered 20270122000006 (the controller): 20270122000004 is taken on production by 20270122000004_share_buyer_ids_any_type (PR #50), and
-- this branch's statement migration moves to 20270122000005.
--
-- Decisions
--   A. ONE read-only RPC, public.alerts_counts(p_company_id uuid, p_filters jsonb default '{}') returns jsonb: one round trip for the whole
--      bell. The existing reports are not combined: they return rows (up to 1000), need four calls, and their rights are not the counts'
--      (report_ar_aging totals_only needs reports.profit.view; a count does not). The dollar rate's age and the subscription's end are
--      already in the app shell and are not read here.
--   B. Result {as_of: now()} || the keys the caller may see; an ABSENT key means "not for you", so a member without the right cannot tell
--      "none" from "not allowed" (a key is never 0-because-forbidden). Counts only: no amount, cost, name, id or row.
--        low_stock   the rows report_low_stock would list (both levels; 'item' only for a caller whose scope is every normal warehouse),
--                    scope and today from private.inv_report_args, the report's own helper - right: any effective permission
--                    'inventory.*' or 'pos.use' (the shell's can.inventory rule), read from my_effective_permissions' source
--                    (role_permissions + company_role_overrides through private.role_grants);
--        expiry      the rows report_expiry would list without `days` (each item's expiry_alert_days; expired batches included) - same right;
--        ar_overdue  the customers report_ar_aging would list with overdue > 0 (an item that is not a credit, owes > 0 and is 1+ days past
--                    due; a debit without a due date is never overdue, O38), over private.customer_open_items - right: sales.customers.view;
--        ap_overdue  the suppliers report_ap_aging would list with overdue > 0 (not an advance, owes > 0, 1+ days past due; a credit line
--                    without a due date is never overdue), over private.supplier_open_items - right: (purchases.payment.post or
--                    purchases.suppliers.manage) AND inventory.cost.view, report_ap_aging's rows right.
--   C. Scope: the caller's branches (all_branches or member_branches) narrowed by branch_ids; a requested branch he does not cover is dropped
--      silently (never widens: an empty scope counts 0), as every report does. branch_ids [] or null = his branches.
--   D. p_filters accepts branch_ids only. Not an object: VALIDATION_FAILED {field:'filters', code:'invalid'}; another key:
--      {field:'filters', code:'unknown_key', key} (one per key, collate "C"); branch_ids not an array (<= 500) of uuid strings:
--      {field:'branch_ids', code:'invalid'}. No new error code.
--   E. Cost per call (it runs after idle on every page of the app, cached 10 minutes by the client): low_stock and expiry stop at 1000
--      (the reports' default page: a count of 1000 means "1000 or more"), so a catalog with many rows below its minimum is not counted to
--      the end on each page; the two agings are counted whole (they are customer- and supplier-sized). The work is the reports' own
--      statements; every count reads by the company's keys (see the Task 11 report for the plans). The AR pass is the dashboard's
--      (customer_open_items, company-wide, nested loops off), the heaviest of the four.
--   F. volatile (so PostgREST runs it read-write and the request hook counts it), security definer, search_path '', statement_timeout 10s;
--      authorize(company, null, null, false): any active member, read-only companies included, two-step enforced by authorize.
--      Rate: ('rpc:alerts_counts', 'user', 30, 60), applied by the request hook (private.check_request). It writes nothing: no audit.
--
-- New: public.alerts_counts(uuid, jsonb) (scripts/rpc-signatures.json 188 -> 189), the rate rule 'rpc:alerts_counts'.
-- No table, no policy, no permission, no error code, no helper. Nothing is redefined.
set local lock_timeout = '5s';

insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds) values ('rpc:alerts_counts', 'user', 30, 60);

-- ================================================================ alerts_counts (A-F)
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
      having coalesce(sum(sb.qty), 0) < i.min_stock
      union all
      select 1
        from public.item_warehouse_settings s
        join public.items i on i.company_id = s.company_id and i.id = s.item_id
        join public.warehouses w on w.company_id = s.company_id and w.id = s.warehouse_id and w.id = any (v_a.o_wh)
        left join public.stock_balances sb on sb.company_id = s.company_id and sb.item_id = s.item_id and sb.warehouse_id = s.warehouse_id
       where s.company_id = p_company_id and s.min_stock > 0 and i.is_active and i.kind = 'stock'
       group by i.id, w.id, s.min_stock
      having coalesce(sum(sb.qty), 0) < s.min_stock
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
              from private.supplier_open_items(p_company_id, null, v_arg) o
             where o.kind <> 'advance' and o.owed > 0
               and not (o.kind = 'credit' and o.due_date is null)             -- a credit line without a due date never falls due
               and v_today - coalesce(o.due_date, o.doc_date) >= 1
             group by o.supplier_id) x
      join public.suppliers s on s.company_id = p_company_id and s.id = x.supplier_id;
    v_out := v_out || jsonb_build_object('ap_overdue', v_n);
  end if;

  return v_out;
end $mzalerts$;
revoke execute on function public.alerts_counts(uuid, jsonb) from public, anon;
grant execute on function public.alerts_counts(uuid, jsonb) to authenticated;
