-- T004 Task 9: the sales reports and the owner dashboard (PRD 07 §3, §4, §10; TRD 03 §10).
-- Adds four read RPCs returning jsonb and two private helpers:
--   private.sales_report_scope   the caller's branches of the company, intersected with the requested ones (the accounting reports' rule)
--   private.sales_report_args    parses and validates p_filters for the three filter-driven reports
--   public.report_owner_dashboard(p_company_id, p_filters)     {branch_ids?}
--   public.report_sales_summary(p_company_id, p_filters)       {from?, to?, branch_ids?, group_by?, limit?}
--   public.report_item_profitability(p_company_id, p_filters)  {from?, to?, branch_ids?, limit?}
--   public.report_shift_z(p_company_id, p_shift_id)
-- Decisions:
--  A. «Sales today» = sum(total_base) of the POSTED invoices dated today (company time zone) minus sum(total_base) of the returns dated today,
--     inside the caller's branches. A cancelled invoice is not a sale (its entry and its reversal net out in the ledger too). Amounts are SDG
--     (base) and include tax, as the customer paid them.
--  B. The month's net profit is report_income_statement's totals.net_income for (first day of the month .. today) over the same branches,
--     called as the caller (so the same permission and cost-confidentiality checks apply): PRD 07 §10 «the same figure». It is present only
--     for reports.profit.view; when the statement refuses (cost_restricted) the key is absent.
--  C. Blocks of the dashboard are present only for the permission that reads them, and ABSENT (not null, not zero) otherwise:
--     sales (sales_today, invoices_today, branch_sales, recent): sales.invoice.create, sales.invoice.post or reports.profit.view;
--     receivables: sales.customers.view (report_ar_aging's totals per currency); net profit, cash_balances (report_cash_movement's closing
--     balances today) and payables (the credit balance of the 'ap' control account in the branches): reports.profit.view; payables is also ABSENT
--     for a caller without inventory.cost.view when an AP line in the branches belongs to a cost-restricted entry (R20, fix wave 1 E1 I-6);
--     low_stock_count, expiring_count (quantities, every member: report_low_stock / report_expiry) and alerts: every member.
--     No cost figure is on the dashboard.
--  D. Alerts: fx_stale (the USD rate in force is older than 24 h, or there is none), sync_issues (open POS sync issues in the branches),
--     negative_stock (report_negative_stock rows), subscription_ending (the subscription, else the trial, ends within 7 days).
--  E. report_sales_summary: sales.invoice.post or reports.profit.view. Rows {key, label, invoices, sales, returns, net} (+ qty and code for
--     item, qty for category) grouped by day | branch | cashier | item | category | customer | payment_method. Document groups use total_base;
--     item / category use the lines' line_total x the document's rate (rounded per line, so a USD document may differ by a cent from its
--     total); payment_method uses document_payments (amount_base - change_amount; refunds of returns by their method). A return belongs to
--     its own date and branch, not to the invoice's. The cashier of a POS invoice is cashier_member_id's user, else posted_by; of a return
--     its creator. totals cover the whole window: {invoices, sales, returns, net}.
--  F. report_item_profitability: reports.profit.view AND inventory.cost.view (else INSUFFICIENT_PERMISSION {code:'cost_restricted'}).
--     Per item: qty (base units sold - returned), sales (lines' net, tax excluded, x rate - returns), cost (- the cost_amount of the sale moves
--     of those invoices - the cost_amount of the return moves), margin, margin_pct (null when sales = 0).
--  G. report_shift_z: the server's Z report of one POS shift (the device has its own offline): the shift's branch must be in the caller's
--     scope and the caller its cashier or a holder of pos.use, sales.invoice.post or reports.profit.view; otherwise NOT_FOUND (a shift is not
--     disclosed). expected_cash is the stored figure of a closed shift, else computed like the close (opening + SDG cash taken net of the
--     change of dollar payments + drawer in - out - the cash refunds attributed to the shift, private.pos_shift_refunds). Also refund_cash, late_cash (cash
--     of documents that reached the shift after its close) and net_difference = difference - late_cash (fix wave 2 round 1, m8).
--  H. All four are VOLATILE security definer with statement_timeout 15s (rate rule rpc:report_*, invariant 13) and p_write = false.
--     Filters: from / to 'YYYY-MM-DD' (to defaults to today, from to the first day of to's month); an unknown key =>
--     {field:'filters', code:'unknown_key', key}; from > to => {field:'from', code:'after_to'}.
--  I. The Bankak receipt image of a bank payment (PRD 04 §4, D8): a PRIVATE storage bucket 'payment-attachments' (5 MB; jpeg, png, webp,
--     pdf). Paths are '<company_id>/<uuid>.<ext>'; document_payments.attachment_path keeps that path. A member of the company who prepares or
--     collects sales (sales.invoice.create or sales.receipt.post) uploads into his company's folder; whoever reads sales documents of the
--     company reads the files. Nothing updates or deletes an attachment (it is evidence of a posted payment). The folder must be a company id
--     (a malformed path is simply not allowed); private.has_permission answers for the caller in that company.

-- ================================================================ private.sales_report_scope
create or replace function private.sales_report_scope(p_company uuid, p_member uuid, p_req uuid[])
returns uuid[]
language sql stable security definer set search_path = ''
as $$
  select coalesce(array_agg(b.id order by b.id), '{}'::uuid[])
    from public.branches b
    join public.company_members m on m.id = p_member and m.company_id = p_company
   where b.company_id = p_company
     and (m.all_branches
          or exists (select 1 from public.member_branches mb where mb.company_id = p_company and mb.member_id = m.id and mb.branch_id = b.id))
     and (p_req is null or cardinality(p_req) = 0 or b.id = any (p_req));
$$;
revoke execute on function private.sales_report_scope(uuid, uuid, uuid[]) from public, anon, authenticated;

-- ================================================================ private.sales_report_args
-- p_kind: 'dash' (branch_ids), 'sum' (+ from, to, group_by, limit), 'prof' (+ from, to, limit)
create or replace function private.sales_report_args(p_company uuid, p_member uuid, p_filters jsonb, p_kind text)
returns table (o_from date, o_to date, o_today date, o_branches uuid[], o_group text, o_limit int)
language plpgsql stable security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  c_date constant text := '^\d{4}-\d{2}-\d{2}$';
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_allowed text[];
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid[];
  v_from date;
  v_to date;
  v_group text := 'day';
  v_limit int := 1000;
begin
  v_allowed := case p_kind when 'dash' then array['branch_ids']
                           when 'sum' then array['branch_ids', 'from', 'to', 'group_by', 'limit']
                           else array['branch_ids', 'from', 'to', 'limit'] end;
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(v_f) k order by k collate "C" loop
    if not v_k = any (v_allowed) then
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
  foreach v_k in array array['from', 'to'] loop
    if v_k = any (v_allowed) and coalesce(jsonb_typeof(v_f -> v_k), 'null') <> 'null' then
      if jsonb_typeof(v_f -> v_k) <> 'string' or (v_f ->> v_k) !~ c_date
         or (v_f ->> v_k) is distinct from to_char(to_date(v_f ->> v_k, 'YYYY-MM-DD'), 'YYYY-MM-DD') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
      elsif v_k = 'from' then
        v_from := (v_f ->> 'from')::date;
      else
        v_to := (v_f ->> 'to')::date;
      end if;
    end if;
  end loop;
  if 'group_by' = any (v_allowed) and coalesce(jsonb_typeof(v_f -> 'group_by'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'group_by') <> 'string'
       or (v_f ->> 'group_by') not in ('day', 'branch', 'cashier', 'item', 'category', 'customer', 'payment_method') then
      v_errors := v_errors || jsonb_build_object('field', 'group_by', 'code', 'invalid');
    else
      v_group := v_f ->> 'group_by';
    end if;
  end if;
  if 'limit' = any (v_allowed) and coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
       or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 5000 then
      v_errors := v_errors || jsonb_build_object('field', 'limit', 'code', 'invalid');
    else
      v_limit := (v_f ->> 'limit')::int;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  select (now() at time zone c.timezone)::date into o_today from public.companies c where c.id = p_company;
  v_to := coalesce(v_to, o_today);
  v_from := coalesce(v_from, date_trunc('month', v_to)::date);
  if v_from > v_to then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'from', 'code', 'after_to')))::text;
  end if;
  o_from := v_from;
  o_to := v_to;
  o_branches := private.sales_report_scope(p_company, p_member, v_req);
  o_group := v_group;
  o_limit := v_limit;
  return next;
end $$;
revoke execute on function private.sales_report_args(uuid, uuid, jsonb, text) from public, anon, authenticated;

-- ================================================================ report_owner_dashboard
-- {as_of, branch_scoped, sales_today?, invoices_today?, branch_sales?:[{branch_id, name, today, month}], recent?:[{kind, id, number, at,
--  party, amount, currency}], receivables?:[{currency, balance, overdue, not_due, customers}] (overdue = past the due date), net_profit_month?, profit_month?:{revenue, expense,
--  net_income}, cash_balances?:{total, boxes:[{cash_account_id, name, kind, currency, branch_name, balance, currency_balance?}]},
--  payables?, low_stock_count, expiring_count, alerts:[{code, ...}]} (decision C: a block the caller may not read is absent).
create or replace function public.report_owner_dashboard(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzdash$
declare
  v_member uuid;
  v_a record;
  v_month date;
  v_sub jsonb := '{}'::jsonb;              -- the branch filter passed on to the reports this one reads
  v_res jsonb;
  v_x jsonb;
  v_nall int;
  v_alerts jsonb := '[]'::jsonb;
  v_age int;
  v_n int;
  v_ends timestamptz;
  v_ap text;
  v_ap_ids uuid[];
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_a from private.sales_report_args(p_company_id, v_member, p_filters, 'dash');
  v_month := date_trunc('month', v_a.o_today)::date;
  if coalesce(jsonb_typeof(p_filters -> 'branch_ids'), 'null') = 'array' and jsonb_array_length(p_filters -> 'branch_ids') > 0 then
    v_sub := jsonb_build_object('branch_ids', to_jsonb(v_a.o_branches));
    if cardinality(v_a.o_branches) = 0 then
      v_sub := jsonb_build_object('branch_ids', jsonb_build_array(gen_random_uuid()));   -- nothing requested is visible: an empty scope downstream too
    end if;
  end if;
  select count(*)::int into v_nall from public.branches b where b.company_id = p_company_id;
  v_res := jsonb_build_object('as_of', v_a.o_today, 'branch_scoped', cardinality(v_a.o_branches) < v_nall);

  -- sales (decision A)
  if private.has_permission(p_company_id, 'sales.invoice.create') or private.has_permission(p_company_id, 'sales.invoice.post')
     or private.has_permission(p_company_id, 'reports.profit.view') then
    with inv as (
      select i.branch_id, i.invoice_date as d, i.total_base as amt
        from public.sales_invoices i
       where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
         and i.invoice_date between v_month and v_a.o_today),
    ret as (
      select r.branch_id, r.return_date as d, r.total_base as amt
        from public.sales_returns r
       where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_month and v_a.o_today),
    br as (
      select b.id, b.name_ar as name,
             coalesce((select sum(inv.amt) from inv where inv.branch_id = b.id and inv.d = v_a.o_today), 0)
               - coalesce((select sum(ret.amt) from ret where ret.branch_id = b.id and ret.d = v_a.o_today), 0) as today,
             coalesce((select sum(inv.amt) from inv where inv.branch_id = b.id), 0)
               - coalesce((select sum(ret.amt) from ret where ret.branch_id = b.id), 0) as month
        from public.branches b
       where b.company_id = p_company_id and b.id = any (v_a.o_branches))
    select jsonb_build_object(
             'sales_today', coalesce((select sum(br.today) from br), 0),
             'invoices_today', (select count(*) from inv where inv.d = v_a.o_today),
             'branch_sales', coalesce((select jsonb_agg(jsonb_build_object('branch_id', br.id, 'name', br.name, 'today', br.today, 'month', br.month)
                                                 order by br.today desc, br.name collate "C") from br), '[]'::jsonb))
      into v_x;
    v_res := v_res || v_x;

    -- the latest operations: posted invoices, returns, posted customer receipts (PRD 07 §3)
    select coalesce(jsonb_agg(t.j order by t.at desc, t.id), '[]'::jsonb) into v_x
      from (
        (select i.posted_at as at, i.id,
                jsonb_build_object('kind', 'sales_invoice', 'id', i.id, 'number', i.number, 'at', i.posted_at, 'party', cu.name,
                                   'amount', i.total, 'currency', i.currency) as j
           from public.sales_invoices i join public.customers cu on cu.company_id = i.company_id and cu.id = i.customer_id
          where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
          order by i.posted_at desc limit 10)
        union all
        (select r.created_at, r.id,
                jsonb_build_object('kind', 'sales_return', 'id', r.id, 'number', r.number, 'at', r.created_at, 'party', cu.name,
                                   'amount', r.total, 'currency', r.currency)
           from public.sales_returns r join public.customers cu on cu.company_id = r.company_id and cu.id = r.customer_id
          where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches)
          order by r.created_at desc limit 10)
        union all
        (select v.posted_at, v.id,
                jsonb_build_object('kind', 'receipt', 'id', v.id, 'number', v.number, 'at', v.posted_at, 'party', cu.name,
                                   'amount', v.amount, 'currency', v.currency)
           from public.vouchers v join public.customers cu on cu.company_id = v.company_id and cu.id = v.party_id
          where v.company_id = p_company_id and v.type = 'receipt' and v.status = 'posted' and v.party_type = 'customer'
            and v.branch_id = any (v_a.o_branches)
          order by v.posted_at desc limit 10)
        order by 1 desc, 2 limit 10) t;
    v_res := v_res || jsonb_build_object('recent', v_x);
  end if;

  -- receivables (report_ar_aging, as the caller)
  if private.has_permission(p_company_id, 'sales.customers.view') then
    v_x := public.report_ar_aging(p_company_id, v_sub);
    v_res := v_res || jsonb_build_object('receivables', coalesce((
      select jsonb_agg(jsonb_build_object('currency', t ->> 'currency', 'balance', (t ->> 'balance')::numeric, 'overdue', (t ->> 'overdue')::numeric,
                                          'not_due', (t ->> 'not_due')::numeric, 'customers', (t ->> 'customers')::int) order by t ->> 'currency')
        from jsonb_array_elements(v_x -> 'totals') t), '[]'::jsonb));
  end if;

  -- profit, cash, payables (decision B, C)
  if private.has_permission(p_company_id, 'reports.profit.view') then
    begin
      v_x := public.report_income_statement(p_company_id, v_sub || jsonb_build_object('from', v_month, 'to', v_a.o_today));
      v_res := v_res || jsonb_build_object('net_profit_month', (v_x -> 'totals' ->> 'net_income')::numeric,
                                           'profit_month', jsonb_build_object('revenue', (v_x -> 'totals' ->> 'revenue')::numeric,
                                                                              'expense', (v_x -> 'totals' ->> 'expense')::numeric,
                                                                              'net_income', (v_x -> 'totals' ->> 'net_income')::numeric));
    exception when sqlstate 'P0001' then
      if sqlerrm <> 'INSUFFICIENT_PERMISSION' then
        raise;
      end if;
    end;

    v_x := public.report_cash_movement(p_company_id, v_sub || jsonb_build_object('from', v_a.o_today, 'to', v_a.o_today));
    v_res := v_res || jsonb_build_object('cash_balances', jsonb_build_object(
      'total', (v_x -> 'totals' ->> 'closing')::numeric,
      'boxes', coalesce((select jsonb_agg(jsonb_build_object('cash_account_id', b ->> 'cash_account_id', 'name', b ->> 'name', 'kind', b ->> 'kind',
                                                             'currency', b ->> 'currency', 'branch_name', b ->> 'branch_name',
                                                             'balance', (b ->> 'closing')::numeric)
                                          || case when b ? 'currency_amounts'
                                                  then jsonb_build_object('currency_balance', (b -> 'currency_amounts' ->> 'closing')::numeric)
                                                  else '{}'::jsonb end)
                           from jsonb_array_elements(v_x -> 'rows') b), '[]'::jsonb)));

    select a.code into v_ap from public.accounts a where a.company_id = p_company_id and a.system_key = 'ap';
    -- R20 (fix wave 1, E1 I-6): the AP lines of a RESTRICTED entry (an opening Dr inventory / Cr AP, a manual stock purchase) carry stock cost; for a
    -- caller without inventory.cost.view whose scan holds such a line the block is ABSENT (decision C), as report_balance_sheet refuses the same scan
    select coalesce(array_agg(a.id), '{}'::uuid[]) into v_ap_ids
      from public.accounts a where a.company_id = p_company_id and v_ap is not null and starts_with(a.code, v_ap);
    if not private.report_scope_restricted(p_company_id, v_a.o_branches, null, 'infinity'::date, v_ap_ids, null, false) then
      v_res := v_res || jsonb_build_object('payables', coalesce((
        select sum(l.credit - l.debit)
          from public.journal_lines l
         where l.company_id = p_company_id and l.account_id = any (v_ap_ids) and l.branch_id = any (v_a.o_branches)), 0));
    end if;
  end if;

  -- quantities (every member)
  v_x := public.report_low_stock(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  v_res := v_res || jsonb_build_object('low_stock_count', (select count(distinct x ->> 'item_id') from jsonb_array_elements(v_x -> 'rows') x));
  v_x := public.report_expiry(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  v_res := v_res || jsonb_build_object('expiring_count', jsonb_array_length(v_x -> 'rows'));

  -- alerts (decision D)
  v_age := private.rate_age_minutes(p_company_id, 'USD', now());
  if v_age is null or v_age > 1440 then
    v_alerts := v_alerts || jsonb_build_object('code', 'fx_stale', 'age_minutes', v_age);
  end if;
  select count(*)::int into v_n from public.sync_issues s
   where s.company_id = p_company_id and s.status = 'open' and s.branch_id = any (v_a.o_branches);
  if v_n > 0 then
    v_alerts := v_alerts || jsonb_build_object('code', 'sync_issues', 'count', v_n);
  end if;
  v_x := public.report_negative_stock(p_company_id, v_sub || '{"limit": 5000}'::jsonb);
  if jsonb_array_length(v_x -> 'rows') > 0 then
    v_alerts := v_alerts || jsonb_build_object('code', 'negative_stock', 'count', jsonb_array_length(v_x -> 'rows'));
  end if;
  select coalesce(c.subscription_ends_at, c.trial_ends_at) into v_ends from public.companies c where c.id = p_company_id;
  if v_ends is not null and v_ends < now() + interval '7 days' then
    v_alerts := v_alerts || jsonb_build_object('code', 'subscription_ending', 'ends_at', v_ends);
  end if;

  return v_res || jsonb_build_object('alerts', v_alerts);
end $mzdash$;
revoke execute on function public.report_owner_dashboard(uuid, jsonb) from public, anon;
grant execute on function public.report_owner_dashboard(uuid, jsonb) to authenticated;

-- ================================================================ report_sales_summary (decision E)
-- {from, to, group_by, rows:[{key, label, invoices, sales, returns, net, qty?, code?}], totals:{invoices, sales, returns, net}, truncated}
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
begin
  v_member := private.authorize(p_company_id, null, null, false);
  if not (private.has_permission(p_company_id, 'sales.invoice.post') or private.has_permission(p_company_id, 'reports.profit.view')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION';
  end if;
  select * into v_a from private.sales_report_args(p_company_id, v_member, p_filters, 'sum');

  with inv as (
    select i.* from public.sales_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to),
  ret as (
    select r.* from public.sales_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_a.o_from and v_a.o_to),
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
                           and i.invoice_date between v_a.o_from and v_a.o_to),
           'sales', s.s, 'returns', r.r, 'net', s.s - r.r)
    into v_totals
    from (select coalesce(sum(i.total_base), 0) as s from public.sales_invoices i
           where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
             and i.invoice_date between v_a.o_from and v_a.o_to) s,
         (select coalesce(sum(r.total_base), 0) as r from public.sales_returns r
           where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_a.o_from and v_a.o_to) r;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'group_by', v_a.o_group, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzsum$;
revoke execute on function public.report_sales_summary(uuid, jsonb) from public, anon;
grant execute on function public.report_sales_summary(uuid, jsonb) to authenticated;

-- ================================================================ report_item_profitability (decision F)
-- {from, to, rows:[{key, code, label, qty, sales, cost, margin, margin_pct}], totals:{sales, cost, margin, margin_pct}, truncated}
create or replace function public.report_item_profitability(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzprof$
declare
  v_member uuid;
  v_a record;
  v_rows jsonb;
  v_trunc boolean;
  v_totals jsonb;
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  if not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  select * into v_a from private.sales_report_args(p_company_id, v_member, p_filters, 'prof');

  with inv as (
    select i.id, i.exchange_rate from public.sales_invoices i
     where i.company_id = p_company_id and i.status = 'posted' and i.branch_id = any (v_a.o_branches)
       and i.invoice_date between v_a.o_from and v_a.o_to),
  ret as (
    select r.id, r.exchange_rate from public.sales_returns r
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and r.return_date between v_a.o_from and v_a.o_to),
  f as (
    select l.item_id, l.base_qty as q, round(l.net * inv.exchange_rate, 2) as s, 0::numeric as c
      from inv join public.sales_invoice_lines l on l.company_id = p_company_id and l.invoice_id = inv.id
    union all
    select l.item_id, - l.base_qty, - round(l.net * ret.exchange_rate, 2), 0
      from ret join public.sales_return_lines l on l.company_id = p_company_id and l.return_id = ret.id
    union all
    select m.item_id, 0, 0, - mc.cost_amount
      from inv join public.stock_moves m on m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = inv.id and m.move_type = 'sale'
      join public.stock_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id
    union all
    select m.item_id, 0, 0, - mc.cost_amount
      from ret join public.stock_moves m on m.company_id = p_company_id and m.source_type = 'sales_return' and m.source_id = ret.id and m.move_type = 'sale_return'
      join public.stock_move_costs mc on mc.company_id = m.company_id and mc.move_id = m.id),
  g as (
    select it.id, it.code, it.name_ar, sum(f.q) as q, sum(f.s) as s, sum(f.c) as c
      from f join public.items it on it.company_id = p_company_id and it.id = f.item_id
     group by it.id, it.code, it.name_ar),
  o as (select g.*, row_number() over (order by g.s - g.c desc, g.code collate "C") as rn from g)
  select coalesce(jsonb_agg(jsonb_build_object('key', o.id, 'code', o.code, 'label', o.name_ar, 'qty', o.q, 'sales', o.s, 'cost', o.c,
                                               'margin', o.s - o.c, 'margin_pct', case when o.s <> 0 then round((o.s - o.c) * 100 / o.s, 2) end)
                            order by o.rn) filter (where o.rn <= v_a.o_limit), '[]'::jsonb),
         count(*) > v_a.o_limit,
         jsonb_build_object('sales', coalesce(sum(o.s), 0), 'cost', coalesce(sum(o.c), 0), 'margin', coalesce(sum(o.s - o.c), 0),
                            'margin_pct', case when coalesce(sum(o.s), 0) <> 0 then round(sum(o.s - o.c) * 100 / sum(o.s), 2) end)
    into v_rows, v_trunc, v_totals
    from o;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzprof$;
revoke execute on function public.report_item_profitability(uuid, jsonb) from public, anon;
grant execute on function public.report_item_profitability(uuid, jsonb) to authenticated;

-- ================================================================ report_shift_z (decision G)
-- {shift_id, branch_id, terminal_id, cashier_member_id, cashier_name, status, opened_at, closed_at, invoices, total,
--  by_method:[{method, currency, amount}], usd_received, opening, cash_in, cash_out, refund_cash, expected_cash, counted_cash, difference, late_cash, net_difference}
create or replace function public.report_shift_z(p_company_id uuid, p_shift_id uuid)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzz$
declare
  v_member uuid;
  v_s public.pos_shifts%rowtype;
  v_inv int;
  v_total numeric;
  v_by jsonb;
  v_usd numeric;
  v_cash numeric;
  v_in numeric;
  v_out numeric;
  v_expected numeric;
  v_ref numeric;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  select * into v_s from public.pos_shifts s where s.company_id = p_company_id and s.id = p_shift_id;
  if not found or not private.can_access_branch(p_company_id, v_s.branch_id)
     or not (v_s.cashier_member_id = v_member or private.has_permission(p_company_id, 'pos.use')
             or private.has_permission(p_company_id, 'sales.invoice.post') or private.has_permission(p_company_id, 'reports.profit.view')) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select count(*)::int, coalesce(sum(i.total), 0) into v_inv, v_total
    from public.sales_invoices i where i.company_id = p_company_id and i.shift_id = v_s.id and i.status = 'posted';
  select coalesce(jsonb_agg(jsonb_build_object('method', t.method, 'currency', t.currency, 'amount', t.amt) order by t.method, t.currency), '[]'::jsonb),
         coalesce(sum(t.amt) filter (where t.method = 'cash_usd'), 0),
         coalesce(sum(t.amt) filter (where t.method = 'cash' and t.currency = 'SDG'), 0) - coalesce(sum(t.chg), 0)
    into v_by, v_usd, v_cash
    from (select p.method, p.currency, sum(p.amount) as amt, sum(case when p.method = 'cash_usd' then p.change_amount else 0 end) as chg
            from public.document_payments p join public.sales_invoices i on i.company_id = p.company_id and i.id = p.document_id
           where p.company_id = p_company_id and p.document_type = 'sales_invoice' and i.shift_id = v_s.id and i.status = 'posted'
           group by p.method, p.currency) t;
  select coalesce(sum(m.amount) filter (where m.kind = 'in'), 0), coalesce(sum(m.amount) filter (where m.kind = 'out'), 0)
    into v_in, v_out
    from public.pos_cash_movements m where m.company_id = p_company_id and m.shift_id = v_s.id;
  -- the cash refunds attributed to this shift (fix wave 2 round 1, E: private.pos_shift_refunds; the close stores them in refund_cash): an open shift's X
  -- report expects what its close will expect
  v_ref := coalesce(v_s.refund_cash, private.pos_shift_refunds(p_company_id, v_s.id, clock_timestamp()));
  v_expected := coalesce(v_s.expected_cash, v_s.opening_cash + v_cash + v_in - v_out - v_ref);

  return jsonb_build_object(
    'shift_id', v_s.id, 'branch_id', v_s.branch_id, 'terminal_id', v_s.terminal_id, 'cashier_member_id', v_s.cashier_member_id,
    'cashier_name', (select p.full_name from public.company_members m left join public.profiles p on p.user_id = m.user_id
                      where m.company_id = p_company_id and m.id = v_s.cashier_member_id),
    'status', v_s.status, 'opened_at', v_s.opened_at, 'closed_at', v_s.closed_at,
    'invoices', v_inv, 'total', v_total, 'by_method', v_by, 'usd_received', v_usd,
    'opening', v_s.opening_cash, 'cash_in', v_in, 'cash_out', v_out, 'refund_cash', v_ref, 'expected_cash', v_expected,
    'counted_cash', v_s.counted_cash, 'difference', case when v_s.counted_cash is not null then v_s.counted_cash - v_expected end,
    -- late_cash: the cash of documents that reached the shift after its close (reversed out of cash over / short); net_difference = what over / short holds
    'late_cash', v_s.late_cash,
    'net_difference', case when v_s.counted_cash is not null then v_s.counted_cash - v_expected - v_s.late_cash end);
end $mzz$;
revoke execute on function public.report_shift_z(uuid, uuid) from public, anon;
grant execute on function public.report_shift_z(uuid, uuid) to authenticated;

-- ================================================================ payment attachments (decision I)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('payment-attachments', 'payment-attachments', false, 5242880, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
on conflict (id) do nothing;

drop policy if exists payment_attachments_insert on storage.objects;
create policy payment_attachments_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'payment-attachments' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.invoice.create') or private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.receipt.post')
             else false end));
drop policy if exists payment_attachments_select on storage.objects;
create policy payment_attachments_select on storage.objects for select to authenticated
  using (bucket_id = 'payment-attachments' and (
        case when (storage.foldername(name))[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             then private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.invoice.create') or private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.invoice.post') or private.has_permission(((storage.foldername(name))[1])::uuid, 'sales.receipt.post') or private.has_permission(((storage.foldername(name))[1])::uuid, 'reports.profit.view')
             else false end));
