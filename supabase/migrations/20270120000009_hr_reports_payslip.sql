-- T005 Task 9: HR reports (تقارير الموارد البشرية) and the payslip share link (قسيمة الراتب) - the DATABASE half (plan-T005 task-9 brief
-- and carry; docs/prd/06-hr-payroll.md §5, §7; docs/prd/07-reports.md §8; docs/prd/04-sales-pos.md §6). The UI is T005 Task 12.
-- Owner decisions: q9 = pay is read with hr.payroll.view only; q11 = a payslip link lives 7 days; Task 8 (I3b) = an advance may have no
-- voucher (a converted overpayment: payroll_line_id + entry_id).
-- New RPCs (added to scripts/rpc-signatures.json): report_payroll_summary, report_advances, report_attendance, report_leave_balances.
-- Changed constraint: private.share_links.share_links_document_type_check (latest: 20270120000003) - adds 'payslip'.
-- Redefined (same signatures, volatility, security definer, search_path and grants; changes marked "T5-9" in the bodies):
--   private.share_check_args(text, uuid)               latest earlier body: 20270120000003_pur_orders.sql - accepts 'payslip';
--   private.share_doc_visible(uuid, text, uuid)        latest earlier body: 20270120000003_pur_orders.sql - the payslip rule (C);
--   public.share_link_create(uuid, text, uuid)         latest earlier body: 20270112000005_sales_share_links.sql - a payslip link expires (B);
--   public.public_document_view(text)                  latest earlier body: 20270120000003_pur_orders.sql - the payslip page (D).
-- NOT redefined: share_link_revoke (20270112000005: it calls share_check_args and share_doc_visible, so it follows them);
--   private.register_share_token (20270113000021: its type CASE ends in `else false`, so a POS device never registers a payslip token -
--   NOT_FOUND; pinned by slip_02).
-- No new private helper, no new permission, no new error code, no table, no backfill.
-- Fix round 1 (review of d8da159; edited in place - not on production): F report_advances shows an employee's code, name, status and
--   ended_on only when his CURRENT branch is in the caller's scope (employees_select), and employee_status filters only such rows;
--   G report_attendance lists only employees whose current branch is in scope and counts only the exception rows of in-scope branches;
--   H report_leave_balances counts the used days of a type without a balance in in-scope branches only.
-- Decisions:
--  A. The four reports: (p_company_id uuid, p_filters jsonb default '{}') returns jsonb, VOLATILE (the user-keyed rate rule rpc:report_*,
--     invariant 13) security definer, statement_timeout 15s, read-only (private.authorize p_write = false). Filters are validated like the
--     sales reports (an unknown key = VALIDATION_FAILED {field:'filters', code:'unknown_key', key}; a malformed value = {field, code:'invalid'});
--     branch_ids, from, to and limit are parsed by private.sales_report_args (reused, not redefined); the branch scope is the caller's
--     branches (private.sales_report_scope inside it) intersected with branch_ids. limit 1..5000 (default 1000) bounds `rows`
--     (truncated:true beyond it); totals always cover everything selected.
--  B. Payslip link (q11): share_link_create sets expires_at = now() + 7 days for a 'payslip' (every other type keeps no expiry). The live
--     link (not revoked, not expired) is returned again with its own expiry; after expiry the next call makes a new token for 7 days.
--  C. Who may share a payslip (private.share_doc_visible 'payslip'): the document is a payroll LINE (payroll_lines.id: one employee in one
--     run); the caller needs hr.payroll.view AND the line's branch (the payroll_lines select policy). A line of a draft or cancelled run is
--     'draft' (doc_id/not_posted); approved or paid runs are 'posted' (a correction run's line is a payslip of its deltas). Anyone else =
--     NOT_FOUND (decision C of 20270112000005: no difference is shown). Revoking needs the same.
--  D. The public payslip page (public_document_view, anon): {type:'payslip', company:{name}, branch:{name_ar, name_en, address, phone},
--     employee:{name, code}, document:{number (the run's), month 'YYYY-MM', kind ('regular'|'correction'), status (the run's), currency 'SDG',
--     salary_currency, salary_basic, days_served, absent_days, late_minutes, overtime_hours, basic, absence, late, overtime, allowances,
--     deductions, adjustments, advances, net, paid_amount}, lines:[{kind ('allowance'|'deduction'), code, name_ar, amount}],
--     adjustments:[{kind, amount}]}. Ruling (privacy, carry 3): NO bank account, NO id of any kind, NO account, NO other employee, NO
--     employer contribution (it is not the employee's pay), NO adjustment reason (free text written by HR for the file, not for the slip),
--     no member, no customer / supplier key.
--  E. report_payroll_summary (hr.payroll.view, read at the line's branch; Review Focus 4: the branch manager, a cashier and an override
--     that withdraws hr.payroll.view are refused INSUFFICIENT_PERMISSION {permission:'hr.payroll.view'}). Filters: branch_ids, from, to
--     (runs whose month is between the month of `from` and `to`; default the current month), group_by 'branch' (default) | 'month' |
--     'employee', employee_id, limit. Lines of APPROVED and PAID runs only, regular AND correction (a correction line holds only its
--     deltas, so each delta counts once and nothing is counted twice); draft and cancelled runs are not counted. Per row and in totals:
--     employees (distinct), basic, absence, late, overtime, allowances, deductions, employer_contributions, adjustments, advances, net,
--     paid, outstanding (= net - paid), wages (= basic - absence - late + overtime + adjustments: what the entry debits to 5211, decision F of
--     20270120000008). By branch: {branch_id, branch_code, branch_name_ar}; by month: {month 'YYYY-MM'}; by employee: {employee_id, code,
--     full_name, branch_id (of his latest line)}. Per branch, net = the credit - debit of 2121, wages = the debit - credit of 5211 and
--     advances = the credit of 1151 on the payroll entries of that branch (hrr_01).
--  F. report_advances (carry 1-3): hr.view, hr.advances.manage, hr.payroll.view, hr.payroll.prepare or hr.payroll.post (the
--     employee_advances select policy of Task 7; the attendance right alone reads none) - else INSUFFICIENT_PERMISSION {permission:'hr.view'};
--     the advance's branch. Filters: branch_ids, employee_id, status ('active'|'settled'|'cancelled'), employee_status ('active'|'ended'),
--     limit. No date window: the balance is today's. NEVER an inner join to vouchers (a converted advance has none). rows per advance: {id,
--     number, employee_id, employee_code, employee_name, employee_status, ended_on, branch_id, advance_date, amount, installments, source
--     ('voucher' | 'payroll_correction'), voucher_number (null for a converted one), source_run_number (the correction run of a converted
--     one), status, cancelled_at, deducted (deducted installments), remaining (scheduled installments of an ACTIVE advance; 0 when settled
--     or cancelled), next_month, postponed (count)}; employees: per employee of those rows {employee_id, code, full_name, status, ended_on,
--     advances, amount, deducted, remaining} - remaining = his 1151 balance (hrr_02), ended employees included (carry 2); totals.
--  G. report_attendance: hr.view or hr.attendance.manage (the brief; the branch manager reads it, a payroll-only accountant does not) - else
--     INSUFFICIENT_PERMISSION {permission:'hr.attendance.manage'}. Filters: branch_ids, from, to (default the current month to today),
--     employee_id, limit. Employees whose CURRENT branch is in scope and who served a day of the window (fix round 1: only them, as
--     employees_select); the exception rows are counted where their own branch (the branch at recording) is in scope. Per
--     employee: days (days served in the window up to today), present_days (days - absent and leave days in that span; q6: present by
--     default), absent_days, leave_days, leave:[{leave_type_id, code, name_ar, days}], late_days, late_minutes, overtime_hours. No pay.
--  H. report_leave_balances: the same rights as G (leave is recorded with attendance). Filters: branch_ids, year (2000..2200, default the
--     company's current year), employee_id, leave_type_id, limit. Employees of in-scope branches who served a day of the year; per active
--     leave type: a type with annual_days: entitled (the stored balance row, else annual_days), used (the row's, else 0), available =
--     entitled - used; a type without (annual_days null): entitled and available null, used = its leave days in attendance that year.
set local lock_timeout = '5s';

-- ================================================================ sharing (B, C, D)
-- the type check (latest: 20270120000003)
alter table private.share_links drop constraint share_links_document_type_check,
  add constraint share_links_document_type_check
  check (document_type in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote', 'purchase_order', 'payslip'));   -- T5-9: payslip

-- ================================================================ private.share_check_args (latest earlier body: 20270120000003)
create or replace function private.share_check_args(p_type text, p_id uuid)
returns void
language plpgsql immutable set search_path = ''
as $$
declare v_errors jsonb := '[]'::jsonb;
begin
  if p_type is null or p_type not in ('sales_invoice', 'sales_return', 'customer_receipt', 'sales_quote', 'purchase_order', 'payslip') then   -- T5-9: payslip
    v_errors := v_errors || jsonb_build_object('field', 'doc_type', 'code', 'invalid');
  end if;
  if p_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'doc_id', 'code', 'required');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
end $$;

-- ================================================================ private.share_doc_visible (latest earlier body: 20270120000003)
create or replace function private.share_doc_visible(p_company uuid, p_type text, p_id uuid)
returns text
language plpgsql stable security definer set search_path = ''
as $$
declare v_branch uuid; v_status text; v_ok boolean;
begin
  if p_type = 'sales_invoice' then
    select i.branch_id, i.status into v_branch, v_status from public.sales_invoices i where i.company_id = p_company and i.id = p_id;
    v_ok := private.has_permission(p_company, 'sales.invoice.create') or private.has_permission(p_company, 'sales.invoice.post')
            or private.has_permission(p_company, 'sales.invoice.cancel') or private.has_permission(p_company, 'sales.receipt.post')
            or private.has_permission(p_company, 'pos.use') or private.has_permission(p_company, 'reports.profit.view');
  elsif p_type = 'sales_return' then
    select r.branch_id, r.status into v_branch, v_status from public.sales_returns r where r.company_id = p_company and r.id = p_id;
    v_ok := private.has_permission(p_company, 'sales.return.post') or private.has_permission(p_company, 'sales.invoice.create')
            or private.has_permission(p_company, 'sales.invoice.post') or private.has_permission(p_company, 'sales.invoice.cancel')
            or private.has_permission(p_company, 'sales.receipt.post') or private.has_permission(p_company, 'pos.use')
            or private.has_permission(p_company, 'reports.profit.view');
  elsif p_type = 'customer_receipt' then
    select v.branch_id, v.status into v_branch, v_status from public.vouchers v
     where v.company_id = p_company and v.id = p_id and v.type = 'receipt' and v.party_type = 'customer';
    v_ok := private.has_permission(p_company, 'cash.vouchers.post') or private.has_permission(p_company, 'cash.expense.post')
            or private.has_permission(p_company, 'reports.profit.view') or private.has_permission(p_company, 'sales.receipt.post');
  elsif p_type = 'sales_quote' then   -- Q: the select policy of sales_quotes (sales_quotes_select); a quote of any status is shareable
    select q.branch_id, 'posted' into v_branch, v_status from public.sales_quotes q where q.company_id = p_company and q.id = p_id;
    v_ok := private.has_permission(p_company, 'sales.invoice.create') or private.has_permission(p_company, 'sales.invoice.post')
            or private.has_permission(p_company, 'pos.use') or private.has_permission(p_company, 'reports.profit.view');
  elsif p_type = 'purchase_order' then   -- PO (decision G): who may WRITE the order (branch scope below); any status is shareable
    select o.branch_id, 'posted' into v_branch, v_status from public.purchase_orders o where o.company_id = p_company and o.id = p_id;
    v_ok := private.has_permission(p_company, 'purchases.order.create') and private.has_permission(p_company, 'inventory.cost.view');
  elsif p_type = 'payslip' then   -- T5-9 (C): a payroll line; hr.payroll.view at the line's branch; a draft / cancelled run is not posted
    select l.branch_id, case when r.status in ('approved', 'paid') then 'posted' else 'draft' end into v_branch, v_status
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = p_company and l.id = p_id;
    v_ok := private.has_permission(p_company, 'hr.payroll.view');
  else
    return null;
  end if;
  if v_branch is null or not v_ok or not private.can_access_branch(p_company, v_branch) then
    return null;
  end if;
  return case when v_status = 'draft' then 'draft' else 'posted' end;
end $$;

-- ================================================================ public.share_link_create (latest earlier body: 20270112000005)
create or replace function public.share_link_create(p_company_id uuid, p_doc_type text, p_doc_id uuid)
returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare v_member uuid; v_state text; v_token text;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  perform private.share_check_args(p_doc_type, p_doc_id);
  v_state := private.share_doc_visible(p_company_id, p_doc_type, p_doc_id);
  if v_state is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_state = 'draft' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'doc_id', 'code', 'not_posted')))::text;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('share:' || p_company_id::text || ':' || p_doc_type || ':' || p_doc_id::text, 0));
  select s.token into v_token from private.share_links s
   where s.company_id = p_company_id and s.document_type = p_doc_type and s.document_id = p_doc_id
     and s.revoked_at is null and (s.expires_at is null or s.expires_at > now())
   order by s.created_at desc, s.id limit 1;
  if v_token is not null then
    return v_token;
  end if;

  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');
  insert into private.share_links (company_id, token, document_type, document_id, created_by, expires_at)
  values (p_company_id, v_token, p_doc_type, p_doc_id, v_member,
          case when p_doc_type = 'payslip' then now() + interval '7 days' end);   -- T5-9 (B, q11): a payslip link lives 7 days
  return v_token;
end $$;

-- ================================================================ public.public_document_view (latest earlier body: 20270120000003)
create or replace function public.public_document_view(p_token text)
returns jsonb
language plpgsql volatile security definer set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_link  record;
  v_rule  record;
  v_doc   jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_more  jsonb;
  v_more_key text;
  v_branch uuid;
  v_customer uuid;
  v_company text;
  v_extra jsonb := '{}'::jsonb;   -- N6: the receipt's named non-invoice settlements and its on-account part
  v_supplier uuid;                 -- PO: the supplier of a purchase order
  v_employee uuid;                 -- T5-9: the employee of a payslip
  v_out jsonb;
begin
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select r.max_hits, r.window_seconds into v_rule from private.rate_limit_rules r where r.scope = 'rpc:public_document_view';
  if found then
    perform private.hit('tok:' || md5(p_token), v_rule.max_hits, v_rule.window_seconds);
  end if;

  select s.company_id, s.document_type, s.document_id into v_link
    from private.share_links s
   where s.token = p_token and s.revoked_at is null and (s.expires_at is null or s.expires_at > now());
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  if v_link.document_type = 'sales_invoice' then
    select i.branch_id, i.customer_id,
           jsonb_build_object('number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'status', i.status, 'currency', i.currency,
                              'subtotal', i.subtotal, 'discount_total', i.discount_total, 'tax_total', i.tax_total, 'total', i.total,
                              'paid_amount', i.paid_amount, 'balance_due', i.balance_due, 'change_amount', i.change_amount, 'notes', i.notes,
                              -- what is STILL owed (the open-amount rule: balance_due is frozen at post; receipts write allocations only); a
                              -- cancelled invoice owes nothing (fix wave 1, E1 I-5)
                              'open_amount', case when i.status = 'posted'
                                                  then greatest(i.balance_due - private.document_allocated(i.company_id, 'sales_invoice', i.id), 0)
                                                  else 0 end)
      into v_branch, v_customer, v_doc
      from public.sales_invoices i
     where i.company_id = v_link.company_id and i.id = v_link.document_id and i.status <> 'draft';
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_invoice_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.invoice_id = v_link.document_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = v_link.company_id and p.document_type = 'sales_invoice' and p.document_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'sales_return' then
    select r.branch_id, r.customer_id,
           jsonb_build_object('number', r.number, 'date', r.return_date, 'status', r.status, 'original_number', oi.number, 'currency', r.currency,
                              'subtotal', r.subtotal, 'discount_total', r.discount_total, 'tax_total', r.tax_total, 'total', r.total,
                              'cash_refund', r.cash_refund, 'balance_credit', r.balance_credit, 'notes', r.notes)
      into v_branch, v_customer, v_doc
      from public.sales_returns r
      left join public.sales_invoices oi on oi.company_id = r.company_id and oi.id = r.original_invoice_id
     where r.company_id = v_link.company_id and r.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_return_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.return_id = v_link.document_id;
      v_more_key := 'payments';
      select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'currency', p.currency, 'amount', p.amount, 'change_amount', p.change_amount)
                                order by p.line_no), '[]'::jsonb)
        into v_more
        from public.document_payments p
       where p.company_id = v_link.company_id and p.document_type = 'sales_return' and p.document_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'sales_quote' then   -- Q: a quote of any status; no cost, no id, no member
    select q.branch_id, q.customer_id,
           jsonb_build_object('number', q.number, 'date', q.quote_date, 'valid_until', q.valid_until,
                              -- Q: judged in the COMPANY zone (the same "today" sales_quote_to_invoice uses), never the server's or the browser's
                              'expired', coalesce(q.valid_until < (now() at time zone co.timezone)::date, false),
                              'status', q.status, 'currency', q.currency, 'subtotal', q.subtotal, 'discount_total', q.discount_total,
                              'tax_total', q.tax_total, 'total', q.total, 'notes', q.notes)
      into v_branch, v_customer, v_doc
      from public.sales_quotes q
      join public.companies co on co.id = q.company_id
     where q.company_id = v_link.company_id and q.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty, 'unit_price', l.unit_price,
                                                   'discount', l.discount + l.header_discount, 'tax_amount', l.tax_amount, 'line_total', l.line_total)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.sales_quote_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.item_units iu on iu.company_id = l.company_id and iu.id = l.item_unit_id
        join public.units u on u.company_id = iu.company_id and u.id = iu.unit_id
       where l.company_id = v_link.company_id and l.quote_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'purchase_order' then   -- PO (decision G): item, unit and quantity only - never a cost, never received_qty
    select o.branch_id, o.supplier_id,
           jsonb_build_object('number', o.number, 'date', o.order_date, 'expected_date', o.expected_date, 'status', o.status, 'notes', o.notes)
      into v_branch, v_supplier, v_doc
      from public.purchase_orders o
     where o.company_id = v_link.company_id and o.id = v_link.document_id;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'item_name_ar', it.name_ar, 'item_name_en', it.name_en,
                                                   'unit_name_ar', u.name_ar, 'unit_name_en', u.name_en, 'qty', l.qty)
                                order by l.line_no), '[]'::jsonb)
        into v_lines
        from public.purchase_order_lines l
        join public.items it on it.company_id = l.company_id and it.id = l.item_id
        join public.units u on u.company_id = l.company_id and u.id = l.unit_id
       where l.company_id = v_link.company_id and l.order_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): one employee's line of an approved / paid run; no id, no bank, no account
    select l.branch_id, l.employee_id,
           jsonb_build_object('number', r.number, 'month', to_char(r.month, 'YYYY-MM'), 'kind', r.kind, 'status', r.status, 'currency', 'SDG',
                              'salary_currency', l.salary_currency, 'salary_basic', l.salary_basic, 'days_served', l.days_served,
                              'absent_days', l.absent_days, 'late_minutes', l.late_minutes, 'overtime_hours', l.overtime_hours,
                              'basic', l.basic, 'absence', l.absence, 'late', l.late, 'overtime', l.overtime, 'allowances', l.allowances,
                              'deductions', l.deductions, 'adjustments', l.adjustments, 'advances', l.advances, 'net', l.net,
                              'paid_amount', l.paid_amount)
      into v_branch, v_employee, v_doc
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = v_link.company_id and l.id = v_link.document_id and r.status in ('approved', 'paid');
    if found then
      -- the employee's own allowances and deductions (an employer contribution is not his pay; no account ids)
      select coalesce(jsonb_agg(jsonb_build_object('kind', x ->> 'kind', 'code', x ->> 'code', 'name_ar', x ->> 'name_ar', 'amount', (x ->> 'amount')::numeric)
                                order by case x ->> 'kind' when 'allowance' then 0 else 1 end, (x ->> 'code') collate "C"), '[]'::jsonb)
        into v_lines
        from public.payroll_lines l, jsonb_array_elements(l.components) x
       where l.company_id = v_link.company_id and l.id = v_link.document_id and x ->> 'kind' in ('allowance', 'deduction');
      v_more_key := 'adjustments';
      select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'amount', a.amount) order by a.created_at, a.id), '[]'::jsonb)
        into v_more
        from public.payroll_adjustments a
       where a.company_id = v_link.company_id and a.line_id = v_link.document_id;
    end if;

  elsif v_link.document_type = 'customer_receipt' then   -- Q: was a bare else (the check constraint allowed three types)
    select v.branch_id, v.party_id,
           jsonb_build_object('number', v.number, 'date', v.voucher_date, 'status', v.status, 'currency', v.currency, 'amount', v.amount,
                              'method', ca.kind, 'reference', v.reference)
      into v_branch, v_customer, v_doc
      from public.vouchers v
      join public.cash_accounts ca on ca.company_id = v.company_id and ca.id = v.cash_account_id
     where v.company_id = v_link.company_id and v.id = v_link.document_id and v.type = 'receipt' and v.party_type = 'customer' and v.status <> 'draft';
    if found then
      v_more_key := 'allocations';
      select coalesce(jsonb_agg(jsonb_build_object('number', i.number, 'currency', a.currency, 'amount', a.amount)
                                order by i.due_date nulls last, i.invoice_date, i.posted_at, i.number collate "C"), '[]'::jsonb)
        into v_more
        from public.voucher_allocations a
        join public.sales_invoices i on i.company_id = a.company_id and i.id = a.document_id
       where a.company_id = v_link.company_id and a.voucher_id = v_link.document_id and a.document_type = 'sales_invoice';
      -- N6: the earlier debts it settled by name (no id: what they are, their date, the customer's own reference of an opening line, the amount),
      -- and the part left on the customer's account (the receipt currency), so the page never calls a named settlement a credit
      v_extra := jsonb_build_object(
        'debit_allocations', (
          select coalesce(jsonb_agg(jsonb_build_object('kind', case when e.source_type = 'customer_opening' then 'opening_balance' else 'earlier_debt' end,
                                                       'date', l.entry_date, 'reference', ol.reference, 'currency', a.currency, 'amount', a.amount)
                                    order by l.entry_date, l.line_no, l.id), '[]'::jsonb)
            from public.voucher_allocations a
            join public.journal_lines l on l.company_id = a.company_id and l.id = a.document_id
            join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
            left join public.customer_opening_lines ol on e.source_type = 'customer_opening' and ol.company_id = e.company_id
                                                      and ol.opening_id = e.source_id and ol.line_no = l.line_no
           where a.company_id = v_link.company_id and a.voucher_id = v_link.document_id and a.document_type = 'customer_debit'),
        'on_account', (private.customer_receipt_result(v_link.company_id, v_link.document_id) -> 'unallocated'));
    end if;
  end if;

  if v_doc is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;

  select c.name into v_company from public.companies c where c.id = v_link.company_id;
  v_out := jsonb_build_object(
    'type', v_link.document_type,
    'company', jsonb_build_object('name', v_company),
    'branch', (select jsonb_build_object('name_ar', b.name_ar, 'name_en', b.name_en, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.company_id = v_link.company_id and b.id = v_branch),
    'customer', (select jsonb_build_object('name', cu.name) from public.customers cu where cu.company_id = v_link.company_id and cu.id = v_customer),
    'document', v_doc,
    'lines', v_lines)
    || case when v_more_key is null then '{}'::jsonb else jsonb_build_object(v_more_key, v_more) end   -- Q: a quote has no payments or allocations
    || v_extra;
  if v_link.document_type = 'purchase_order' then   -- PO: the supplier's name in place of a customer
    v_out := (v_out - 'customer')
             || jsonb_build_object('supplier', (select jsonb_build_object('name', s.name) from public.suppliers s
                                                 where s.company_id = v_link.company_id and s.id = v_supplier));
  elsif v_link.document_type = 'payslip' then   -- T5-9 (D): the employee's name and code in place of a customer (no bank account, no id)
    v_out := (v_out - 'customer')
             || jsonb_build_object('employee', (select jsonb_build_object('name', e.full_name, 'code', e.code) from public.employees e
                                                 where e.company_id = v_link.company_id and e.id = v_employee));
  end if;
  return v_out;
end $$;

revoke all on function private.share_doc_visible(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.share_check_args(text, uuid) from public, anon, authenticated;
revoke all on function public.share_link_create(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.share_link_create(uuid, text, uuid) to authenticated;
revoke all on function public.public_document_view(text) from public, anon, authenticated;
grant execute on function public.public_document_view(text) to anon;

-- ================================================================ report_payroll_summary (A, E; new)
create or replace function public.report_payroll_summary(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzhrps$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_group text := 'branch';
  v_emp uuid;
  v_a record;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  -- pay is read with hr.payroll.view only (q9, Review Focus 4)
  v_member := private.authorize(p_company_id, 'hr.payroll.view', null, false);
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'group_by'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'group_by') <> 'string' or (v_f ->> 'group_by') not in ('branch', 'month', 'employee') then
      v_errors := v_errors || jsonb_build_object('field', 'group_by', 'code', 'invalid');
    else
      v_group := v_f ->> 'group_by';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'employee_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'employee_id') <> 'string' or (v_f ->> 'employee_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'invalid');
    else
      v_emp := (v_f ->> 'employee_id')::uuid;
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- branch_ids, from, to, limit (an unknown key, from > to) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'group_by' - 'employee_id', 'prof');

  with ln as (
    select l.employee_id, l.branch_id, l.run_id, r.month, l.created_at,
           l.basic, l.absence, l.late, l.overtime, l.allowances, l.deductions, l.employer_contributions, l.adjustments, l.advances, l.net, l.paid_amount
      from public.payroll_lines l
      join public.payroll_runs r on r.company_id = l.company_id and r.id = l.run_id
     where l.company_id = p_company_id and r.status in ('approved', 'paid')   -- regular and correction runs: each delta once
       and r.month between date_trunc('month', v_a.o_from)::date and v_a.o_to
       and l.branch_id = any (v_a.o_branches) and (v_emp is null or l.employee_id = v_emp)),
  g as (
    select case v_group when 'branch' then x.branch_id::text when 'month' then to_char(x.month, 'YYYY-MM') else x.employee_id::text end as key,
           count(distinct x.employee_id) as employees, count(distinct x.run_id) as runs,
           sum(x.basic) as basic, sum(x.absence) as absence, sum(x.late) as late, sum(x.overtime) as overtime, sum(x.allowances) as allowances,
           sum(x.deductions) as deductions, sum(x.employer_contributions) as employer_contributions, sum(x.adjustments) as adjustments,
           sum(x.advances) as advances, sum(x.net) as net, sum(x.paid_amount) as paid,
           (array_agg(x.branch_id order by x.month desc, x.created_at desc))[1] as last_branch
      from ln x group by 1),
  lab as (
    select g.*,
           case v_group when 'branch' then (select jsonb_build_object('branch_id', b.id, 'branch_code', b.code, 'branch_name_ar', b.name_ar)
                                              from public.branches b where b.company_id = p_company_id and b.id = g.key::uuid)
                        when 'month' then jsonb_build_object('month', g.key)
                        else (select jsonb_build_object('employee_id', e.id, 'code', e.code, 'full_name', e.full_name, 'branch_id', g.last_branch)
                                from public.employees e where e.company_id = p_company_id and e.id = g.key::uuid) end as head,
           case v_group when 'branch' then (select b.code from public.branches b where b.company_id = p_company_id and b.id = g.key::uuid)
                        when 'employee' then (select e.code from public.employees e where e.company_id = p_company_id and e.id = g.key::uuid)
                        else g.key end as sort_key
      from g),
  fin as (
    select lab.*, row_number() over (order by lab.sort_key collate "C", lab.key) as rn from lab)
  select (select coalesce(jsonb_agg(f.head || jsonb_build_object(
                    'employees', f.employees, 'runs', f.runs, 'basic', f.basic, 'absence', f.absence, 'late', f.late, 'overtime', f.overtime,
                    'allowances', f.allowances, 'deductions', f.deductions, 'employer_contributions', f.employer_contributions,
                    'adjustments', f.adjustments, 'advances', f.advances, 'net', f.net, 'paid', f.paid, 'outstanding', f.net - f.paid,
                    'wages', f.basic - f.absence - f.late + f.overtime + f.adjustments)
                  order by f.rn), '[]'::jsonb)
            from fin f where f.rn <= v_a.o_limit),
         (select count(*) > v_a.o_limit from fin),
         (select jsonb_build_object(
                   'employees', count(distinct x.employee_id), 'runs', count(distinct x.run_id),
                   'basic', coalesce(sum(x.basic), 0), 'absence', coalesce(sum(x.absence), 0), 'late', coalesce(sum(x.late), 0),
                   'overtime', coalesce(sum(x.overtime), 0), 'allowances', coalesce(sum(x.allowances), 0),
                   'deductions', coalesce(sum(x.deductions), 0), 'employer_contributions', coalesce(sum(x.employer_contributions), 0),
                   'adjustments', coalesce(sum(x.adjustments), 0), 'advances', coalesce(sum(x.advances), 0), 'net', coalesce(sum(x.net), 0),
                   'paid', coalesce(sum(x.paid_amount), 0), 'outstanding', coalesce(sum(x.net - x.paid_amount), 0),
                   'wages', coalesce(sum(x.basic - x.absence - x.late + x.overtime + x.adjustments), 0))
            from ln x)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('from', date_trunc('month', v_a.o_from)::date, 'to', v_a.o_to, 'group_by', v_group, 'rows', v_rows,
                            'totals', v_totals, 'truncated', v_trunc);
end $mzhrps$;
revoke execute on function public.report_payroll_summary(uuid, jsonb) from public, anon;
grant execute on function public.report_payroll_summary(uuid, jsonb) to authenticated;

-- ================================================================ report_advances (A, F; new)
create or replace function public.report_advances(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzhrad$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_emp uuid;
  v_status text;
  v_estatus text;
  v_limit int := 1000;
  v_a record;
  v_rows jsonb;
  v_emps jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- the employee_advances select policy (Task 7, fix round 1 I2): never the attendance right alone
  if not (private.has_permission(p_company_id, 'hr.view') or private.has_permission(p_company_id, 'hr.advances.manage')
          or private.has_permission(p_company_id, 'hr.payroll.view') or private.has_permission(p_company_id, 'hr.payroll.prepare')
          or private.has_permission(p_company_id, 'hr.payroll.post')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'hr.view')::text;
  end if;
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'employee_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'employee_id') <> 'string' or (v_f ->> 'employee_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'invalid');
    else
      v_emp := (v_f ->> 'employee_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'status'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'status') <> 'string' or (v_f ->> 'status') not in ('active', 'settled', 'cancelled') then
      v_errors := v_errors || jsonb_build_object('field', 'status', 'code', 'invalid');
    else
      v_status := v_f ->> 'status';
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'employee_status'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'employee_status') <> 'string' or (v_f ->> 'employee_status') not in ('active', 'ended') then
      v_errors := v_errors || jsonb_build_object('field', 'employee_status', 'code', 'invalid');
    else
      v_estatus := v_f ->> 'employee_status';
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
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- branch_ids (an unknown key) by the sales reports' parser; no date window (the balance is today's)
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'employee_id' - 'status' - 'employee_status' - 'limit', 'dash');

  with adv as (
    select a.id, a.number, a.employee_id, a.branch_id, a.advance_date, a.amount, a.installments, a.status, a.cancelled_at, a.created_at,
           a.voucher_id, a.payroll_line_id,
           -- fix round 1 (F): the employee's identity only where employees_select would show him (his CURRENT branch in scope); an
           -- advance of an in-scope branch whose employee moved out keeps its amounts (employee_advances_select) without his name
           case when e.branch_id = any (v_a.o_branches) then e.code end as emp_code,
           case when e.branch_id = any (v_a.o_branches) then e.full_name end as full_name,
           case when e.branch_id = any (v_a.o_branches) then e.status end as emp_status,
           case when e.branch_id = any (v_a.o_branches) then e.ended_on end as ended_on
      from public.employee_advances a
      join public.employees e on e.company_id = a.company_id and e.id = a.employee_id
     where a.company_id = p_company_id and a.branch_id = any (v_a.o_branches)
       and (v_emp is null or a.employee_id = v_emp) and (v_status is null or a.status = v_status)
       and (v_estatus is null or (e.status = v_estatus and e.branch_id = any (v_a.o_branches)))),   -- fix round 1: no filtering on a hidden status
  ins as (
    select i.advance_id,
           coalesce(sum(i.amount) filter (where i.status = 'deducted'), 0) as deducted,
           coalesce(sum(i.amount) filter (where i.status = 'scheduled'), 0) as scheduled,
           min(i.month) filter (where i.status = 'scheduled') as next_month,
           count(*) filter (where i.status = 'postponed') as postponed
      from public.advance_installments i
     where i.company_id = p_company_id and i.advance_id in (select adv.id from adv)
     group by i.advance_id),
  r as (
    select adv.*, coalesce(ins.deducted, 0) as deducted,
           case when adv.status = 'active' then coalesce(ins.scheduled, 0) else 0::numeric(20, 2) end as remaining,
           case when adv.status = 'active' then ins.next_month end as next_month, coalesce(ins.postponed, 0) as postponed,
           v.number as voucher_number,   -- carry 1: a LEFT join, a converted advance has no voucher
           (select pr.number from public.payroll_lines pl join public.payroll_runs pr on pr.company_id = pl.company_id and pr.id = pl.run_id
             where pl.company_id = p_company_id and pl.id = adv.payroll_line_id) as source_run_number,
           row_number() over (order by adv.emp_code collate "C", adv.advance_date, adv.created_at, adv.id) as rn
      from adv
      left join ins on ins.advance_id = adv.id
      left join public.vouchers v on v.company_id = p_company_id and v.id = adv.voucher_id)
  select (select coalesce(jsonb_agg(jsonb_build_object(
                    'id', r.id, 'number', r.number, 'employee_id', r.employee_id, 'employee_code', r.emp_code, 'employee_name', r.full_name,
                    'employee_status', r.emp_status, 'ended_on', r.ended_on, 'branch_id', r.branch_id, 'advance_date', r.advance_date,
                    'amount', r.amount, 'installments', r.installments,
                    'source', case when r.voucher_id is not null then 'voucher' else 'payroll_correction' end,
                    'voucher_number', r.voucher_number, 'source_run_number', r.source_run_number, 'status', r.status,
                    'cancelled_at', r.cancelled_at, 'deducted', r.deducted, 'remaining', r.remaining,
                    'next_month', to_char(r.next_month, 'YYYY-MM'), 'postponed', r.postponed)
                  order by r.rn), '[]'::jsonb)
            from r where r.rn <= v_limit),
         (select count(*) > v_limit from r),
         (select coalesce(jsonb_agg(x.o order by x.code collate "C", x.employee_id), '[]'::jsonb)
            from (select r.employee_id, min(r.emp_code) as code,
                         jsonb_build_object('employee_id', r.employee_id, 'code', min(r.emp_code), 'full_name', min(r.full_name),
                                            'status', min(r.emp_status), 'ended_on', min(r.ended_on), 'advances', count(*),
                                            'amount', sum(r.amount), 'deducted', sum(r.deducted), 'remaining', sum(r.remaining)) as o
                    from r group by r.employee_id) x),
         (select jsonb_build_object('advances', count(*), 'employees', count(distinct r.employee_id), 'amount', coalesce(sum(r.amount), 0),
                                    'deducted', coalesce(sum(r.deducted), 0), 'remaining', coalesce(sum(r.remaining), 0)) from r)
    into v_rows, v_trunc, v_emps, v_totals;

  return jsonb_build_object('rows', v_rows, 'employees', v_emps, 'totals', v_totals, 'truncated', v_trunc);
end $mzhrad$;
revoke execute on function public.report_advances(uuid, jsonb) from public, anon;
grant execute on function public.report_advances(uuid, jsonb) to authenticated;

-- ================================================================ report_attendance (A, G; new)
create or replace function public.report_attendance(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzhrat$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_emp uuid;
  v_a record;
  v_end date;
  v_rows jsonb;
  v_totals jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- the brief: hr.view or hr.attendance.manage (the branch manager); never any pay in the answer
  if not (private.has_permission(p_company_id, 'hr.view') or private.has_permission(p_company_id, 'hr.attendance.manage')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'hr.attendance.manage')::text;
  end if;
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'employee_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'employee_id') <> 'string' or (v_f ->> 'employee_id') !~ c_uuid then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'employee_id', 'code', 'invalid')))::text;
    end if;
    v_emp := (v_f ->> 'employee_id')::uuid;
  end if;
  -- branch_ids, from, to (default the current month), limit (an unknown key, from > to) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'employee_id', 'prof');
  v_end := least(v_a.o_to, v_a.o_today);   -- days served are counted up to today

  with ad as (
    select d.employee_id, d.day, d.status, d.leave_type_id, d.late_minutes, d.overtime_hours
      from public.attendance_days d
     where d.company_id = p_company_id and d.branch_id = any (v_a.o_branches) and d.day between v_a.o_from and v_a.o_to
       and (v_emp is null or d.employee_id = v_emp)),
  em as (
    select e.id, e.code, e.full_name, e.branch_id, e.status, e.hired_on, e.ended_on,
           greatest(v_a.o_from, e.hired_on) as s, least(v_end, coalesce(e.ended_on, v_end)) as t
      from public.employees e
     where e.company_id = p_company_id and (v_emp is null or e.id = v_emp)
       -- fix round 1 (G): only employees the caller could read (employees_select: the CURRENT branch in scope); their days in an
       -- out-of-scope branch are not counted (ad is already limited to in-scope branches)
       and e.branch_id = any (v_a.o_branches) and e.hired_on <= v_a.o_to and (e.ended_on is null or e.ended_on >= v_a.o_from)),
  agg as (
    select em.*, greatest(em.t - em.s + 1, 0) as days,
           (select count(*) from ad where ad.employee_id = em.id and ad.status in ('absent', 'leave') and ad.day between em.s and em.t) as off_days,
           (select count(*) from ad where ad.employee_id = em.id and ad.status = 'absent') as absent_days,
           (select count(*) from ad where ad.employee_id = em.id and ad.status = 'leave') as leave_days,
           (select count(*) from ad where ad.employee_id = em.id and ad.late_minutes > 0) as late_days,
           (select coalesce(sum(ad.late_minutes), 0) from ad where ad.employee_id = em.id) as late_minutes,
           (select coalesce(sum(ad.overtime_hours), 0) from ad where ad.employee_id = em.id) as overtime_hours,
           (select coalesce(jsonb_agg(jsonb_build_object('leave_type_id', q.leave_type_id, 'code', q.code, 'name_ar', q.name_ar, 'days', q.n)
                                      order by q.code collate "C"), '[]'::jsonb)
              from (select ad.leave_type_id, lt.code, lt.name_ar, count(*) as n
                      from ad join public.leave_types lt on lt.company_id = p_company_id and lt.id = ad.leave_type_id
                     where ad.employee_id = em.id and ad.status = 'leave' group by ad.leave_type_id, lt.code, lt.name_ar) q) as leave,
           row_number() over (order by em.code collate "C", em.id) as rn
      from em)
  select (select coalesce(jsonb_agg(jsonb_build_object(
                    'employee_id', g.id, 'code', g.code, 'full_name', g.full_name, 'branch_id', g.branch_id, 'status', g.status,
                    'days', g.days, 'present_days', greatest(g.days - g.off_days, 0), 'absent_days', g.absent_days, 'leave_days', g.leave_days,
                    'leave', g.leave, 'late_days', g.late_days, 'late_minutes', g.late_minutes, 'overtime_hours', g.overtime_hours)
                  order by g.rn), '[]'::jsonb)
            from agg g where g.rn <= v_a.o_limit),
         (select count(*) > v_a.o_limit from agg),
         (select jsonb_build_object('employees', count(*), 'absent_days', coalesce(sum(g.absent_days), 0), 'leave_days', coalesce(sum(g.leave_days), 0),
                                    'late_days', coalesce(sum(g.late_days), 0), 'late_minutes', coalesce(sum(g.late_minutes), 0),
                                    'overtime_hours', coalesce(sum(g.overtime_hours), 0)) from agg g)
    into v_rows, v_trunc, v_totals;

  return jsonb_build_object('from', v_a.o_from, 'to', v_a.o_to, 'rows', v_rows, 'totals', v_totals, 'truncated', v_trunc);
end $mzhrat$;
revoke execute on function public.report_attendance(uuid, jsonb) from public, anon;
grant execute on function public.report_attendance(uuid, jsonb) to authenticated;

-- ================================================================ report_leave_balances (A, H; new)
create or replace function public.report_leave_balances(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $mzhrlb$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_member uuid;
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_errors jsonb := '[]'::jsonb;
  v_emp uuid;
  v_type uuid;
  v_year int;
  v_limit int := 1000;
  v_a record;
  v_ys date;
  v_ye date;
  v_rows jsonb;
  v_trunc boolean;
begin
  v_member := private.authorize(p_company_id, null, null, false);
  -- the same rights as report_attendance (leave is recorded with attendance)
  if not (private.has_permission(p_company_id, 'hr.view') or private.has_permission(p_company_id, 'hr.attendance.manage')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'hr.attendance.manage')::text;
  end if;
  if jsonb_typeof(v_f) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'filters', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'employee_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'employee_id') <> 'string' or (v_f ->> 'employee_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'employee_id', 'code', 'invalid');
    else
      v_emp := (v_f ->> 'employee_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'leave_type_id'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'leave_type_id') <> 'string' or (v_f ->> 'leave_type_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'leave_type_id', 'code', 'invalid');
    else
      v_type := (v_f ->> 'leave_type_id')::uuid;
    end if;
  end if;
  if coalesce(jsonb_typeof(v_f -> 'year'), 'null') <> 'null' then
    if jsonb_typeof(v_f -> 'year') <> 'number' or (v_f ->> 'year')::numeric <> trunc((v_f ->> 'year')::numeric)
       or (v_f ->> 'year')::numeric < 2000 or (v_f ->> 'year')::numeric > 2200 then
      v_errors := v_errors || jsonb_build_object('field', 'year', 'code', 'invalid');
    else
      v_year := (v_f ->> 'year')::int;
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
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  -- branch_ids (an unknown key) by the sales reports' parser
  select * into v_a from private.sales_report_args(p_company_id, v_member, v_f - 'employee_id' - 'leave_type_id' - 'year' - 'limit', 'dash');
  v_year := coalesce(v_year, extract(year from v_a.o_today)::int);
  v_ys := make_date(v_year, 1, 1);
  v_ye := make_date(v_year, 12, 31);

  with em as (
    select e.id, e.code, e.full_name, e.branch_id, e.status, row_number() over (order by e.code collate "C", e.id) as rn
      from public.employees e
     where e.company_id = p_company_id and e.branch_id = any (v_a.o_branches) and (v_emp is null or e.id = v_emp)
       and e.hired_on <= v_ye and (e.ended_on is null or e.ended_on >= v_ys)),
  lt as (
    select t.id, t.code, t.name_ar, t.annual_days, t.paid
      from public.leave_types t
     where t.company_id = p_company_id and t.is_active and (v_type is null or t.id = v_type))
  select (select coalesce(jsonb_agg(jsonb_build_object(
                    'employee_id', em.id, 'code', em.code, 'full_name', em.full_name, 'branch_id', em.branch_id, 'status', em.status,
                    'balances', (
                      select coalesce(jsonb_agg(jsonb_build_object(
                               'leave_type_id', lt.id, 'code', lt.code, 'name_ar', lt.name_ar, 'paid', lt.paid,
                               'entitled', b.entitled, 'used', b.used, 'available', b.entitled - b.used)
                               order by lt.code collate "C"), '[]'::jsonb)
                        from lt
                        cross join lateral (
                          select case when lt.annual_days is null then null::numeric(6, 1)
                                      else coalesce(lb.entitled, lt.annual_days::numeric(6, 1)) end as entitled,
                                 case when lt.annual_days is null
                                      then (select count(*)::numeric(6, 1) from public.attendance_days d
                                             where d.company_id = p_company_id and d.employee_id = em.id and d.leave_type_id = lt.id
                                               and d.status = 'leave' and d.day between v_ys and v_ye
                                               and d.branch_id = any (v_a.o_branches))   -- fix round 1 (H): in-scope branches only
                                      else coalesce(lb.used, 0::numeric(6, 1)) end as used
                            from (select 1) one
                            left join public.leave_balances lb on lb.company_id = p_company_id and lb.employee_id = em.id
                                                              and lb.leave_type_id = lt.id and lb.year = v_year) b))
                  order by em.rn), '[]'::jsonb)
            from em where em.rn <= v_limit),
         (select count(*) > v_limit from em)
    into v_rows, v_trunc;

  return jsonb_build_object('year', v_year, 'rows', v_rows, 'truncated', v_trunc);
end $mzhrlb$;
revoke execute on function public.report_leave_balances(uuid, jsonb) from public, anon;
grant execute on function public.report_leave_balances(uuid, jsonb) to authenticated;
