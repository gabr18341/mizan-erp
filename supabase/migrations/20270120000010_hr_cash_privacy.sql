-- T005 Task 8b: payroll and advance vouchers in the box are hidden from a member without the payroll rights (owner decision 3, 2026-12-12:
-- «حجب سندات الرواتب و السلف في الصندوق عمن لا يملك صلاحية الرواتب» - the cashier and the branch manager see the box movement in aggregate only).
-- (plan-T005 task-8b brief.) Task 13's performance migration, planned as 000010, is to be renumbered 20270120000011.
-- Decisions:
--  A. Which vouchers. A payroll pay voucher (payroll_payments.voucher_id) is read only with hr.payroll.view; an advance voucher (an
--     employee_advances.voucher_id, or any voucher with party_type 'employee') with hr.payroll.view or hr.advances.manage; in both cases at
--     the voucher's branch (private.can_access_branch). The rule hides the voucher row, its journal entry, the reversal entry of a cancelled
--     one, their lines, their audit rows, and the receipt image (payment_attachments_select reads vouchers under the caller's RLS,
--     20270113000019, so it follows by itself). The payroll approve entry (source 'payroll_run') is aggregated since Task 8 and stays visible.
--     A converted advance (Task 8, I3b: voucher_id null, the correction run's entry) has no voucher: nothing to hide.
--  B. ONE private helper, private.hr_cash_hidden_ids(p_company) -> uuid[]: the ids of the vouchers the CALLER may not read AND of their
--     entries and reversal entries (uuids are unique across tables, so one array serves the voucher and the journal tests). Justification
--     (the brief allows one helper "if it avoids copying the rule in 5 places"): the rule is read by three select policies, audit_log_list,
--     report_general_ledger and three voucher RPCs (8 places). Computed once per statement: the policies call it in an uncorrelated
--     sub-select over the caller's companies (an InitPlan), the functions once into a variable. Security definer, stable, search_path ''; it
--     answers only for a member (an empty array otherwise, so it is no oracle); executable by authenticated like the other policy helpers.
--  C. RLS (latest earlier bodies: vouchers_select 20270120000006_pur_payments_reports.sql; journal_entries_select / journal_lines_select
--     20261218000005_acc_cost_confidentiality.sql): every existing condition is kept; "not (id / entry_id = any (hidden ids))" is added.
--     voucher_allocations is unchanged: a payroll / advance voucher has no allocations (they settle customer / supplier documents only).
--  D. Reports. report_general_ledger (any account, so the box, 2121, 1151 and 1155 alike): the hidden lines stay in every sum (opening,
--     totals, closing, running balance) and are listed as ONE line per (day, account, branch, currency): entry_id null, number null,
--     description «رواتب وسلف», source_type 'payroll_cash', no memo, no party, gross debit and credit, amount_currency = the NET in the
--     line currency (signed: + in, - out; fix round 1, m3), "aggregated": true. Its paging key is
--     (date, «رواتب وسلف», rank in the day) - query 1 counts it up to the cursor by that key. The other box readers need no change and are
--     proved unchanged per role: report_cash_movement (sums per box), report_owner_dashboard (its cash balances are report_cash_movement's;
--     its recent list is customer receipts and purchase invoices), report_shift_z / pos_shift_close (POS shift data, never vouchers: the Z
--     report and the cash count are untouched), report_trial_balance / income statement / balance sheet / interbranch (sums).
--  E. RPCs: voucher_cancel, voucher_post and voucher_save_draft (an existing draft) answer NOT_FOUND for a hidden voucher; cancel and post
--     test it before the permission (no oracle), save_draft after its upfront type permission (unchanged). Who may cancel / post is unchanged.
--     voucher_save_draft refuses an employee party to a caller without hr.payroll.view / hr.advances.manage (VALIDATION_FAILED
--     {field:'party_type', code:'not_allowed', needs:['hr.payroll.view','hr.advances.manage']}; fix round 1, m4: its own field, since
--     party/not_allowed already means "no party on this type", and the rights that may act; the screen names them,
--     errors.fieldAt.party_type.not_allowed): he could not read the voucher back (ruling).
--  F. Share links: the only voucher document type is 'customer_receipt' (a receipt from a customer), never a payroll / advance voucher:
--     share_link_create / public_document_view need no change (proved NOT_FOUND).
-- New: private.hr_cash_hidden_ids(uuid). No new RPC (rpc-signatures.json unchanged), no new table, no new error code, no backfill.
-- Redefined (same signatures, volatility, security definer, search_path and grants; changes marked "T5-8b" in the bodies):
--   public.audit_log_list(uuid, jsonb)          latest earlier body: 20270120000008_hr_payroll.sql
--   public.voucher_cancel(uuid, uuid, text)     latest earlier body: 20270120000008_hr_payroll.sql
--   public.voucher_post(uuid, uuid)             latest earlier body: 20270120000006_pur_payments_reports.sql
--   public.voucher_save_draft(uuid, jsonb)      latest earlier body: 20270120000007_hr_core.sql
--   public.report_general_ledger(uuid, jsonb)   latest earlier body: 20261218000005_acc_cost_confidentiality.sql
-- Fix round 1 (review of a75a348..cfebd00; edited in place - not on production): m3 the aggregated GL line's amount_currency is the net,
--   m4 the employee-party refusal is party_type/not_allowed with the rights that may act; tests: paging across the aggregated cursor, a USD
--   box, the payroll approve entry visible to the branch manager.
set local lock_timeout = '5s';

-- ================================================================ private.hr_cash_hidden_ids (B)
create or replace function private.hr_cash_hidden_ids(p_company uuid)
returns uuid[]
language sql stable security definer set search_path = ''
as $$
  with me as (
    select private.has_permission(p_company, 'hr.payroll.view') as pay,
           private.has_permission(p_company, 'hr.advances.manage') as adv,
           array(select b.id from public.branches b where b.company_id = p_company and private.can_access_branch(p_company, b.id)) as brs
     where private.is_member(p_company)),
  cls as (   -- the class of each voucher: 'pay' = a payroll pay voucher; 'adv' = an advance voucher or any employee voucher
    select pp.voucher_id as id, 'pay' as k from public.payroll_payments pp where pp.company_id = p_company and pp.voucher_id is not null
    union all
    select ea.voucher_id, 'adv' from public.employee_advances ea where ea.company_id = p_company
    union all
    select v.id, 'adv' from public.vouchers v where v.company_id = p_company and v.party_type = 'employee'),
  hid as (
    select distinct v.id, v.journal_entry_id, v.reversal_entry_id
      from cls
      join public.vouchers v on v.company_id = p_company and v.id = cls.id
      cross join me
     where not (v.branch_id = any (me.brs) and (me.pay or (cls.k = 'adv' and me.adv))))
  select coalesce(array_agg(x.id), '{}'::uuid[])
    from hid cross join lateral unnest(array[hid.id, hid.journal_entry_id, hid.reversal_entry_id]) as x(id)
   where x.id is not null;
$$;
revoke execute on function private.hr_cash_hidden_ids(uuid) from public, anon;
grant execute on function private.hr_cash_hidden_ids(uuid) to authenticated;

-- ================================================================ the select policies (C)
-- vouchers_select (latest earlier body: 20270120000006_pur_payments_reports.sql). Unchanged except the marked T5-8b condition.
drop policy if exists vouchers_select on public.vouchers;
create policy vouchers_select on public.vouchers
  for select to authenticated using (
    ((select private.has_permission(company_id, 'cash.vouchers.post'))
     or (select private.has_permission(company_id, 'cash.expense.post'))
     or (select private.has_permission(company_id, 'reports.profit.view'))
     or (type = 'payment' and party_type = 'supplier' and (select private.has_permission(company_id, 'purchases.payment.post'))))   -- T5-6
    and ((select private.can_access_branch(company_id, branch_id))
         or exists (select 1 from public.cash_accounts d
                     where d.company_id = vouchers.company_id and d.id = vouchers.to_cash_account_id
                       and private.can_access_branch(d.company_id, d.branch_id)))
    -- T5-8b: not a payroll / advance voucher the caller may not read (the hidden ids of his companies, once per statement)
    and not (id = any (array(select unnest(private.hr_cash_hidden_ids(m.company_id)) from public.company_members m
                              where m.user_id = (select auth.uid()) and m.status = 'active'))));

-- journal_entries_select / journal_lines_select (latest earlier bodies: 20261218000005_acc_cost_confidentiality.sql). Unchanged except the
-- marked T5-8b condition (the entry, or the reversal entry, of a hidden voucher).
alter policy journal_entries_select on public.journal_entries using (
  ((select private.has_permission(company_id, 'reports.profit.view'))
   or (select private.has_permission(company_id, 'accounting.journal.post')))
  and (select private.can_access_branch(company_id, branch_id))
  and (company_id = any (array(select m.company_id from public.company_members m
                                    where m.user_id = (select auth.uid()) and m.status = 'active'
                                      and private.has_permission(m.company_id, 'inventory.cost.view')))
       -- the creator reads a restricted draft only while he saved it last (updated_by is null until somebody edits it)
       or (status = 'draft' and created_by = (select auth.uid()) and coalesce(updated_by, created_by) = (select auth.uid()))
       or not private.entry_cost_restricted(company_id, id, draft_lines))
  -- T5-8b
  and not (id = any (array(select unnest(private.hr_cash_hidden_ids(m.company_id)) from public.company_members m
                            where m.user_id = (select auth.uid()) and m.status = 'active'))));
alter policy journal_lines_select on public.journal_lines using (
  ((select private.has_permission(company_id, 'reports.profit.view'))
   or (select private.has_permission(company_id, 'accounting.journal.post')))
  and (select private.can_access_branch(company_id, branch_id))
  and (company_id = any (array(select m.company_id from public.company_members m
                                    where m.user_id = (select auth.uid()) and m.status = 'active'
                                      and private.has_permission(m.company_id, 'inventory.cost.view')))
       or not private.entry_cost_restricted(company_id, entry_id, null))
  -- T5-8b
  and not (entry_id = any (array(select unnest(private.hr_cash_hidden_ids(m.company_id)) from public.company_members m
                                  where m.user_id = (select auth.uid()) and m.status = 'active'))));

-- ================================================================ audit_log_list (latest earlier body: 20270120000008_hr_payroll.sql) (A)
-- Unchanged except the marked T5-8b lines.
create or replace function public.audit_log_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_limit int := 50;
  v_table text; v_action text;
  v_record uuid; v_user uuid;
  v_from timestamptz; v_to timestamptz;
  v_cur_at timestamptz; v_cur_id bigint;
  v_field text := 'filters';
  v_rows jsonb; v_count int; v_next jsonb;
  v_cost boolean;   -- CC
  v_pay boolean;    -- T5-7 (fix round 1, I3)
  v_adv boolean;    -- T5-7 (fix round 1, I3)
  v_hid uuid[];     -- T5-8b
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_pay := private.has_permission(p_company_id, 'hr.payroll.view');                            -- T5-7
  v_adv := v_pay or private.has_permission(p_company_id, 'hr.advances.manage');                -- T5-7
  v_hid := private.hr_cash_hidden_ids(p_company_id);                                           -- T5-8b

  begin
    if jsonb_typeof(v_f) <> 'object' then raise exception 'x'; end if;
    v_field := 'limit';
    if v_f ? 'limit' then
      if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
         or (v_f ->> 'limit')::numeric < 1 or (v_f ->> 'limit')::numeric > 200 then
        raise exception 'x';
      end if;
      v_limit := (v_f ->> 'limit')::int;
    end if;
    v_field := 'table_name';  v_table  := nullif(v_f ->> 'table_name', '');
    v_field := 'action';      v_action := nullif(v_f ->> 'action', '');
    v_field := 'record_id';   v_record := nullif(v_f ->> 'record_id', '')::uuid;
    v_field := 'user_id';     v_user   := nullif(v_f ->> 'user_id', '')::uuid;
    v_field := 'from';        v_from   := nullif(v_f ->> 'from', '')::timestamptz;
    v_field := 'to';          v_to     := nullif(v_f ->> 'to', '')::timestamptz;
    v_field := 'cursor';
    if v_f ? 'cursor' and jsonb_typeof(v_f -> 'cursor') <> 'null' then
      v_cur_at := (v_f -> 'cursor' ->> 'occurred_at')::timestamptz;
      v_cur_id := (v_f -> 'cursor' ->> 'id')::bigint;
      if v_cur_at is null or v_cur_id is null then raise exception 'x'; end if;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', v_field, 'code', 'invalid')))::text;
  end;

  select coalesce(jsonb_agg(to_jsonb(t) order by t.occurred_at desc, t.id desc), '[]'::jsonb), count(*)
    into v_rows, v_count
    from (select l.* from audit.log l
           where l.company_id = p_company_id
             and (v_table is null or l.table_name = v_table)
             and (v_record is null or l.record_id = v_record)
             and (v_user is null or l.user_id = v_user)
             and (v_action is null or l.action = v_action)
             and (v_from is null or l.occurred_at >= v_from)
             and (v_to is null or l.occurred_at <= v_to)
             and (v_cur_at is null or (l.occurred_at, l.id) < (v_cur_at, v_cur_id))
             -- CC (R20 rule 6): a caller without inventory.cost.view gets no row that carries a line of a restricted entry: the rows
             -- of journal_lines (debit / credit) of a restricted entry, and the rows of journal_entries of a restricted entry
             -- (its post event carries the total) or whose old / new draft lines name a cost-sensitive account (a draft edited
             -- later keeps its earlier images hidden). Rows of every other table, and of unrestricted entries, are listed.
             and (v_cost
                  or l.table_name not in ('journal_entries', 'journal_lines')
                  or not (case when l.table_name = 'journal_lines'
                               then private.entry_cost_restricted(l.company_id, (coalesce(l.new_data, l.old_data) ->> 'entry_id')::uuid, null)
                               else private.entry_cost_restricted(l.company_id, l.record_id, l.new_data -> 'draft_lines')
                                    or private.entry_cost_restricted(l.company_id, null, l.old_data -> 'draft_lines') end))
             -- CC (R21): while the company's opening data holds a restricted entry, the opening import batches (their result carries the
             -- 3214 balance) and the opening_apply events (opening_balance, difference) are not listed to a caller without the permission
             -- (the opening test is evaluated inside this statement, in its snapshot, once: an uncorrelated sub-select)
             and ((select not private.opening_cost_restricted(p_company_id))
                  or (l.table_name <> 'opening_import_batches' and l.action <> 'opening_apply'))
             -- T5-7 (fix round 1, I3; q9): salaries and pay components (their row images carry the amounts) only with hr.payroll.view;
             -- advances and their installments (amounts, schedules, postponements) with hr.advances.manage or hr.payroll.view
             and (v_pay or l.table_name not in ('employee_salary', 'employee_components'))
             and (v_adv or l.table_name not in ('employee_advances', 'advance_installments'))
             -- T5-8 (carry 4): the payroll rows (lines, adjustments, payments, runs) and the pay component rates only with hr.payroll.view
             and (v_pay or l.table_name not in ('payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments',
                                                'payroll_payment_lines', 'pay_components'))
             -- T5-8b: the rows of a payroll / advance voucher the caller may not read, of its entry and reversal, and of their lines
             and (cardinality(v_hid) = 0
                  or not coalesce(case l.table_name
                            when 'vouchers' then l.record_id = any (v_hid)
                            when 'journal_entries' then l.record_id = any (v_hid)
                            when 'journal_lines' then (coalesce(l.new_data, l.old_data) ->> 'entry_id')::uuid = any (v_hid)
                            when 'voucher_allocations' then (coalesce(l.new_data, l.old_data) ->> 'voucher_id')::uuid = any (v_hid)
                            else false end, false))
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;
revoke execute on function public.audit_log_list(uuid, jsonb) from public, anon;
grant execute on function public.audit_log_list(uuid, jsonb) to authenticated;

-- ================================================================ voucher_cancel (latest earlier body: 20270120000008_hr_payroll.sql) (E)
-- Unchanged except the marked T5-8b test.
create or replace function public.voucher_cancel(p_company_id uuid, p_voucher_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_to_branch uuid;
  v_reason text := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  v_today date;
  v_rev uuid;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  -- T5-8b: a payroll / advance voucher the caller may not read is not found (before the permission test: no oracle)
  if not found or v.id = any (private.hr_cash_hidden_ids(p_company_id)) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;

  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if v.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;

  if v.status = 'posted' then
    -- T5-8 (fix round 1, I1): the rows the AFTER UPDATE triggers of this cancel lock (private.employee_advance_voucher_cancel,
    -- private.payroll_payment_voucher_cancel) are locked NOW, before reverse_journal takes the branch's journal sequence row: the employee
    -- then his advance (the order of payroll_run_approve: employees -> advances -> sequence), or the pay record then its run (the order of
    -- payroll_run_pay: run -> sequence). Taking them after the sequence row deadlocked against an approve / a pay (concurrency 29e, 29f).
    if v.type = 'payment' and v.party_type = 'employee' then
      perform 1 from public.employees e where e.company_id = p_company_id and e.id = v.party_id for no key update of e;
      perform 1 from public.employee_advances a where a.company_id = p_company_id and a.voucher_id = v.id for update of a;
    elsif v.type = 'payment' and v.party_id is null then
      perform 1 from public.payroll_payments p where p.company_id = p_company_id and p.voucher_id = v.id for update of p;
      perform 1 from public.payroll_runs r
       where r.company_id = p_company_id
         and r.id = (select p.run_id from public.payroll_payments p where p.company_id = p_company_id and p.voucher_id = v.id)
       for update of r;
      -- fix round 2 (N2): and the payroll lines the trigger will give the amounts back to (an absorbed correction line too: advance_cancel
      -- locks it before the sequence row as well)
      perform 1 from public.payroll_lines l
       where l.company_id = p_company_id
         and l.id in (select x.line_id from public.payroll_payment_lines x join public.payroll_payments p on p.company_id = x.company_id and p.id = x.payment_id
                       where p.company_id = p_company_id and p.voucher_id = v.id)
       order by l.id for update of l;
    end if;
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    v_rev := private.reverse_journal(p_company_id, v.journal_entry_id, v_today, v_reason);
  end if;

  update public.vouchers x
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = now(), cancelled_by = auth.uid(),
         reversal_entry_id = v_rev, draft_allocations = null, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'cancel', 'vouchers', v.id, v.number,
    jsonb_build_object('reason', v_reason, 'was', v.status, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v.id, 'number', v.number, 'status', 'cancelled', 'reversal_entry_id', v_rev);
end $$;
revoke execute on function public.voucher_cancel(uuid, uuid, text) from public, anon;
grant execute on function public.voucher_cancel(uuid, uuid, text) to authenticated;

-- ================================================================ voucher_post (latest earlier body: 20270120000006_pur_payments_reports.sql) (E)
-- Unchanged except the marked T5-8b test.
create or replace function public.voucher_post(p_company_id uuid, p_voucher_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_to_branch uuid;
begin
  perform private.authorize(p_company_id, null);

  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id for update;
  -- T5-8b: a payroll / advance voucher the caller may not read is not found (before the permission test: no oracle)
  if not found or v.id = any (private.hr_cash_hidden_ids(p_company_id)) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_perm := case when v.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm, v.branch_id);
  if v.to_cash_account_id is not null then
    select c.branch_id into v_to_branch from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    perform private.authorize(p_company_id, v_perm, v_to_branch);
  end if;
  -- T002A: a retry of a post that succeeded (lost response): the same result, nothing written
  if v.status = 'posted' and v.client_request_id is not null and v.posted_by is not distinct from auth.uid() then
    return jsonb_build_object('id', v.id, 'number', v.number, 'status', 'posted', 'journal_entry_id', v.journal_entry_id,
                              'warnings', '[]'::jsonb, 'replayed', true);
  end if;
  if v.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v.status)::text;
  end if;
  -- T5-6 fix round 1 (m1): a draft naming a purchase document is posted only with the rights of supplier_payment_post AND
  -- inventory.cost.view, at the voucher's branch and at each document's branch (voucher_save_draft judges the same)
  if jsonb_typeof(v.draft_allocations) = 'array'
     and exists (select 1 from jsonb_array_elements(v.draft_allocations) e
                  where e ->> 'document_type' in ('purchase_invoice', 'supplier_credit', 'purchase_return')) then
    perform private.authorize(p_company_id, 'purchases.payment.post', v.branch_id);
    perform private.authorize(p_company_id, 'inventory.cost.view', v.branch_id);
    perform private.authorize(p_company_id, 'purchases.payment.post', x.b)
       from (select coalesce(pi.branch_id, pr.branch_id, jl.branch_id) as b
               from jsonb_array_elements(v.draft_allocations) e
               left join public.purchase_invoices pi on e ->> 'document_type' = 'purchase_invoice' and pi.company_id = p_company_id
                                                    and pi.id = (e ->> 'document_id')::uuid
               left join public.purchase_returns pr on e ->> 'document_type' = 'purchase_return' and pr.company_id = p_company_id
                                                   and pr.id = (e ->> 'document_id')::uuid
               left join public.journal_lines jl on e ->> 'document_type' = 'supplier_credit' and jl.company_id = p_company_id
                                                and jl.id = (e ->> 'document_id')::uuid) x
      where x.b is not null;
  end if;

  return private.voucher_post_core(p_company_id, p_voucher_id, clock_timestamp());
end $$;
revoke execute on function public.voucher_post(uuid, uuid) from public, anon;
grant execute on function public.voucher_post(uuid, uuid) to authenticated;

-- ================================================================ voucher_save_draft (latest earlier body: 20270120000007_hr_core.sql) (E)
-- Unchanged except the two marked T5-8b blocks.
create or replace function public.voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_type text;
  v_perm text;
  v_id uuid;
  v_cur public.vouchers%rowtype;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_cash_id uuid;
  v_to_id uuid;
  v_counter uuid;
  v_cfield text;
  v_acc public.accounts%rowtype;
  v_ptype text;
  v_pid uuid;
  v_amount numeric;
  v_date date;
  v_ref text;
  v_notes text;
  v_att text;
  v_allocs jsonb := null;
  v_a jsonb;
  v_i int := 0;
  v_sum numeric := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_did uuid;
  v_aamt numeric;
  v_old_to uuid;
  v_currency text;
  v_has_party boolean;
  v_req uuid;                      -- T002A
  v_replay boolean := false;       -- T002A
  v_date_given boolean := false;   -- T002A
  v_cname text;                    -- T002A
  v_cur_to uuid;                   -- T002A
  v_soft int := 0;                 -- T002D: errors that only reflect today's state
begin
  -- the type chooses the permission
  if p_voucher is not null and jsonb_typeof(p_voucher) = 'object' and jsonb_typeof(p_voucher -> 'type') = 'string'
     and (p_voucher ->> 'type') in ('receipt', 'payment', 'transfer', 'expense') then
    v_type := p_voucher ->> 'type';
  end if;
  v_perm := case when v_type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm);

  if p_voucher is null or jsonb_typeof(p_voucher) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'voucher', 'code', 'invalid')))::text;
  end if;
  if v_type is null then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
  end if;

  -- an existing draft: lock it, the caller must cover its branches, it must still be a draft, its type is fixed
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_voucher ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  -- T002A: the request id (only for a new voucher; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_voucher -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_voucher ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
    -- T5-8b: a payroll / advance voucher the caller may not read is not found
    if not found or v_cur.id = any (private.hr_cash_hidden_ids(p_company_id)) then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
    if v_cur.to_cash_account_id is not null then
      select c.branch_id into v_old_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
      perform private.authorize(p_company_id, 'cash.vouchers.post', v_old_to);
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    if v_type is not null and v_type <> v_cur.type then
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
    end if;
  end if;

  -- the boxes (scope is checked the moment a box is found)
  if coalesce(jsonb_typeof(p_voucher -> 'cash_account_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_voucher -> 'cash_account_id') <> 'string' then raise exception 'x'; end if;
      v_cash_id := (p_voucher ->> 'cash_account_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    end;
  end if;
  if v_cash_id is not null then
    select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cash_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      v_soft := v_soft + 1;   -- T002D
      v_cash_id := null;
    else
      perform private.authorize(p_company_id, v_perm, v_cash.branch_id);
      if not v_cash.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        v_soft := v_soft + 1;   -- T002D
      end if;
    end if;
  end if;

  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_voucher -> 'to_cash_account_id') <> 'string' then raise exception 'x'; end if;
        v_to_id := (p_voucher ->> 'to_cash_account_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'invalid');
      end;
    end if;
    if v_to_id is not null then
      select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_to_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_found');
        v_soft := v_soft + 1;   -- T002D
        v_to_id := null;
      else
        perform private.authorize(p_company_id, v_perm, v_to.branch_id);
        if v_to.id = v_cash_id then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'same_account');
        elsif v_cash_id is not null and v_to.currency <> v_cash.currency then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'currency_mismatch');
        elsif not v_to.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        end if;
      end if;
    end if;
  elsif coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') <> 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_allowed');
  end if;
  v_currency := v_cash.currency;

  -- amount (JSON number, > 0; SDG 2 decimals, USD 4)
  if coalesce(jsonb_typeof(p_voucher -> 'amount'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
  elsif jsonb_typeof(p_voucher -> 'amount') <> 'number' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
  else
    v_amount := (p_voucher ->> 'amount')::numeric;
    if v_amount <= 0 or v_amount >= 1000000000000
       or (v_currency is not null and v_amount <> round(v_amount, case when v_currency = 'SDG' then 2 else 4 end)) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
      v_amount := null;
    end if;
  end if;

  -- date
  if coalesce(jsonb_typeof(p_voucher -> 'voucher_date'), 'null') = 'null' then
    select coalesce(v_cur.voucher_date, (now() at time zone c.timezone)::date) into v_date
      from public.companies c where c.id = p_company_id;
  else
    begin
      if jsonb_typeof(p_voucher -> 'voucher_date') <> 'string' or (p_voucher ->> 'voucher_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_voucher ->> 'voucher_date')::date;
      v_date_given := true;   -- T002A
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'voucher_date', 'code', 'invalid');
    end;
  end if;

  -- texts
  if coalesce(jsonb_typeof(p_voucher -> 'reference'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'reference') = 'string' and char_length(btrim(p_voucher ->> 'reference')) <= 120 then
      v_ref := nullif(btrim(p_voucher ->> 'reference'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_voucher -> 'notes'), 'null') <> 'null' or coalesce(jsonb_typeof(p_voucher -> 'note'), 'null') <> 'null' then
    if jsonb_typeof(coalesce(p_voucher -> 'notes', p_voucher -> 'note')) = 'string'
       and char_length(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note'))) <= 500 then
      v_notes := nullif(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note')), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  -- attachment: a path inside the company's own storage prefix (the string only; no bucket is touched here)
  if coalesce(jsonb_typeof(p_voucher -> 'attachment_path'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'attachment_path') = 'string'
       and char_length(p_voucher ->> 'attachment_path') <= 500
       and (p_voucher ->> 'attachment_path') like (p_company_id::text || '/_%')
       and (p_voucher ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
      v_att := p_voucher ->> 'attachment_path';
    else
      v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
    end if;
  end if;

  -- party
  v_has_party := coalesce(jsonb_typeof(p_voucher -> 'party_type'), 'null') <> 'null'
              or coalesce(jsonb_typeof(p_voucher -> 'party_id'), 'null') <> 'null';
  if v_has_party then
    if v_type in ('expense', 'transfer') then
      v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'not_allowed');
    else
      begin
        if jsonb_typeof(p_voucher -> 'party_type') is distinct from 'string'
           or (p_voucher ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(p_voucher -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := p_voucher ->> 'party_type';
        v_pid := (p_voucher ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'invalid');
      end;
      -- T5-3 (P23): the party must exist in the company. customer: public.customers, supplier: public.suppliers (never deleted, so this
      -- is a payload error, not a soft one); T5-7: employee: public.employees (never deleted either).
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pid))
              or (v_ptype = 'employee' and not exists (select 1 from public.employees x where x.company_id = p_company_id and x.id = v_pid))) then   -- T5-7
        v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found');
      end if;
      -- T5-8b: an employee voucher is hidden from a caller without hr.payroll.view / hr.advances.manage: he does not write one (he could
      -- not read it back)
      if v_ptype = 'employee' and not (private.has_permission(p_company_id, 'hr.payroll.view')
                                       or private.has_permission(p_company_id, 'hr.advances.manage')) then
        -- fix round 1 (m4): its own field (party/not_allowed already means "no party on this type") and who may act
        v_errors := v_errors || jsonb_build_object('field', 'party_type', 'code', 'not_allowed',
                                                   'needs', jsonb_build_array('hr.payroll.view', 'hr.advances.manage'));
      end if;
    end if;
  end if;

  -- the counter account: an expense category, or the other side of a party-less receipt / payment
  v_cfield := case when v_type = 'expense' then 'category_account_id' else 'counter_account_id' end;
  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'counter_account_id'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed');
    end if;
  elsif v_type is not null then
    if coalesce(jsonb_typeof(p_voucher -> v_cfield), 'null') = 'null' then
      if v_type = 'expense' or not v_has_party then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'required');
      end if;
    elsif v_has_party and v_type <> 'expense' then
      v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'conflict');
    else
      begin
        if jsonb_typeof(p_voucher -> v_cfield) <> 'string' then raise exception 'x'; end if;
        v_counter := (p_voucher ->> v_cfield)::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'invalid');
      end;
      if v_counter is not null then
        select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_counter;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_found');
          v_soft := v_soft + 1;   -- T002D
          v_counter := null;
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'group');
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        elsif v_type = 'expense' and v_acc.type <> 'expense' then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_expense');
        elsif v_type = 'expense' and v_acc.system_key is not null then
          -- final review S2: never an engine account (fx_loss 5511, cogs 5111, salaries 5211, ...)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        elsif v_type <> 'expense' and (v_acc.system_key is not null or v_acc.is_control   -- CA
              or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id)) then
          -- never a box / bank account (it would move another branch's cash) nor a system account (control accounts)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        end if;
      end if;
    end if;
  end if;

  -- allocations: only a customer receipt, a supplier payment or (T5-6) a receipt from a supplier settles documents (existence is checked at posting)
  if coalesce(jsonb_typeof(p_voucher -> 'allocations'), 'null') <> 'null' then
    if not ((v_type = 'receipt' and v_ptype = 'customer') or (v_type = 'payment' and v_ptype = 'supplier')
            or (v_type = 'receipt' and v_ptype = 'supplier')) then   -- T5-6 (A)
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_allowed');
    elsif jsonb_typeof(p_voucher -> 'allocations') <> 'array' then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
    else
      v_allocs := '[]'::jsonb;
      for v_a in select e from jsonb_array_elements(p_voucher -> 'allocations') e loop
        v_i := v_i + 1;
        begin
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'document_type') is distinct from 'string'
             or jsonb_typeof(v_a -> 'document_id') is distinct from 'string' or jsonb_typeof(v_a -> 'amount') is distinct from 'number' then
            raise exception 'x';
          end if;
          v_dtype := v_a ->> 'document_type';
          v_did := (v_a ->> 'document_id')::uuid;
          v_aamt := (v_a ->> 'amount')::numeric;
          if v_aamt <= 0 or v_aamt <> round(v_aamt, 4) or v_aamt >= 1000000000000
             or (v_dtype || ':' || v_did::text) = any (v_seen) then
            raise exception 'x';
          end if;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid', 'line', v_i);
          continue;
        end;
        v_seen := v_seen || (v_dtype || ':' || v_did::text);
        if not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'unknown_document_type', 'line', v_i);
          continue;
        elsif not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype and s.party_type = v_ptype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
          continue;
        elsif not exists (select 1 from private.settlement_sources s
                           where s.document_type = v_dtype
                             and coalesce(s.voucher_type, case s.party_type when 'customer' then 'receipt' else 'payment' end) = v_type) then
          -- T5-6 (A): the direction rule of private.allocate_settlement, judged at save too
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'wrong_direction', 'line', v_i);
          continue;
        end if;
        v_sum := v_sum + v_aamt;
        v_allocs := v_allocs || jsonb_build_object('document_type', v_dtype, 'document_id', v_did, 'amount', v_aamt);
      end loop;
      if jsonb_array_length(v_allocs) = 0 then
        v_allocs := null;
      end if;
      -- T5-6 fix round 1 (m1): naming a purchase document (an invoice, a supplier credit line, a return) also needs the rights of
      -- supplier_payment_post AND inventory.cost.view (q8), at the voucher's branch and at each document's branch
      if v_allocs is not null and exists (select 1 from jsonb_array_elements(v_allocs) e
                                           where e ->> 'document_type' in ('purchase_invoice', 'supplier_credit', 'purchase_return')) then
        perform private.authorize(p_company_id, 'purchases.payment.post', v_cash.branch_id);
        perform private.authorize(p_company_id, 'inventory.cost.view', v_cash.branch_id);
        perform private.authorize(p_company_id, 'purchases.payment.post', x.b)
           from (select coalesce(pi.branch_id, pr.branch_id, jl.branch_id) as b
                   from jsonb_array_elements(v_allocs) e
                   left join public.purchase_invoices pi on e ->> 'document_type' = 'purchase_invoice' and pi.company_id = p_company_id
                                                        and pi.id = (e ->> 'document_id')::uuid
                   left join public.purchase_returns pr on e ->> 'document_type' = 'purchase_return' and pr.company_id = p_company_id
                                                       and pr.id = (e ->> 'document_id')::uuid
                   left join public.journal_lines jl on e ->> 'document_type' = 'supplier_credit' and jl.company_id = p_company_id
                                                    and jl.id = (e ->> 'document_id')::uuid) x
          where x.b is not null;
      end if;
    end if;
  end if;

  -- T002D: payload-shape errors refuse at once; errors that only reflect today's state do not refuse a repeat of an
  -- earlier save of the same request (looked up first) and are raised only for a NEW voucher
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    -- T002A: a repeat of an earlier save of the same request
    if v_req is not null then
      select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
      v_replay := found;
    end if;
    if not v_replay and jsonb_array_length(v_errors) > 0 then   -- T002D
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, to_cash_account_id,
                                     counter_account_id, party_type, party_id, currency, exchange_rate, amount, reference, notes,
                                     attachment_path, draft_allocations, created_by, client_request_id)
        values (v_id, p_company_id, v_cash.branch_id, v_type, 'draft', v_date, v_cash.id, v_to_id, v_counter, v_ptype, v_pid,
                v_cash.currency, case when v_cash.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att, v_allocs, auth.uid(), v_req);
      exception when unique_violation then
        -- T002A: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'vouchers_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002A: the caller must cover the stored voucher's branches, as for an existing draft
      perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
      if v_cur.to_cash_account_id is not null then
        select c.branch_id into v_cur_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
        perform private.authorize(p_company_id, 'cash.vouchers.post', v_cur_to);
      end if;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_cur.status = 'cancelled'   -- T002D: a cancelled voucher is not "the same request": the form takes a new key
         or v_cur.type is distinct from v_type or v_cur.amount is distinct from v_amount
         or v_cur.cash_account_id is distinct from v_cash.id or v_cur.to_cash_account_id is distinct from v_to_id
         or v_cur.counter_account_id is distinct from v_counter
         or v_cur.party_type is distinct from v_ptype or v_cur.party_id is distinct from v_pid
         or (v_date_given and v_cur.voucher_date is distinct from v_date) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.vouchers v
       set branch_id = v_cash.branch_id, voucher_date = v_date, cash_account_id = v_cash.id, to_cash_account_id = v_to_id,
           counter_account_id = v_counter, party_type = v_ptype, party_id = v_pid, currency = v_cash.currency,
           exchange_rate = case when v_cash.currency = 'SDG' then 1 end, amount = v_amount, reference = v_ref, notes = v_notes,
           attachment_path = v_att, draft_allocations = v_allocs, updated_at = now(), updated_by = auth.uid()
     where v.company_id = p_company_id and v.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

revoke execute on function public.voucher_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.voucher_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ report_general_ledger (latest earlier body: 20261218000005_acc_cost_confidentiality.sql) (D)
-- Unchanged except the marked T5-8b lines. Grants restated as in 20261218000005.
create or replace function public.report_general_ledger(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_acc public.accounts%rowtype;
  v_ids uuid[];
  v_sg int;
  v_cur boolean;
  v_pre numeric;
  v_dr numeric;
  v_cr numeric;
  v_cursor numeric;
  v_cpre numeric;
  v_crng numeric;
  v_ccur numeric;
  v_open numeric;
  v_copen numeric;
  v_rows jsonb;
  v_pnet numeric;
  v_pcs numeric;
  v_next jsonb;
  v_res jsonb;
  v_omit boolean;   -- CC
  v_hid uuid[];                                -- T5-8b: the payroll / advance vouchers the caller may not read, their entries and reversals
  v_agg jsonb := '[]'::jsonb;                  -- T5-8b: their lines in the range, one aggregated line per (day, account, branch, currency)
  v_hcur numeric := 0;                         -- T5-8b: the aggregated lines up to the cursor
  v_hccur numeric := 0;                        -- T5-8b
  v_lbl constant text := 'رواتب وسلف';         -- T5-8b: the label (and the number used to order the aggregated line)
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'gl');
  if v_a.o_account is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'account_id', 'code', 'required')))::text;
  end if;
  select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_a.o_account;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  -- CC (R20 rule 5): the ledger of a cost-sensitive account is refused for a caller without inventory.cost.view
  if v_acc.is_cost_sensitive and not private.has_permission(p_company_id, 'inventory.cost.view') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;
  v_sg := case when v_acc.type in ('asset', 'expense') then 1 else -1 end;
  v_cur := v_acc.currency <> 'SDG';
  v_ids := array(select a.id from public.accounts a
                  where a.company_id = p_company_id and starts_with(a.code, v_acc.code));
  -- CC: lines of restricted entries are left out of both queries below (opening balance, totals, page, running balance); v_omit
  -- says whether any such line exists in the scan (the same account / branch / date scan as query 1): the flag of the result
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false);
  -- T5-8b (owner decision 3): the lines of the hidden payroll / advance vouchers stay in every sum (opening, totals, balances), but the
  -- page lists them as ONE line per day, account, branch and currency, labelled «رواتب وسلف», without entry, number, memo or party.
  -- That line is ordered as (its date, the label, its rank in the day) - the key the cursor carries - so query 1 counts it up to the
  -- cursor by that key, not by the hidden lines' own numbers.
  v_hid := private.hr_cash_hidden_ids(p_company_id);
  if cardinality(v_hid) > 0 then
    select coalesce(jsonb_agg(jsonb_build_object('entry_date', g.entry_date, 'rn', g.rn, 'account_id', g.account_id, 'code', g.code,
                                                 'branch_id', g.branch_id, 'currency', g.currency,
                                                 'debit', g.debit, 'credit', g.credit, 'cs', g.cs)
                              order by g.entry_date, g.rn), '[]'::jsonb)
      into v_agg
      from (select l.entry_date, l.account_id, a.code, l.branch_id, l.currency,
                   sum(l.debit) as debit, sum(l.credit) as credit,
                   sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end) as cs,
                   row_number() over (partition by l.entry_date order by a.code collate "C", l.branch_id, l.currency) as rn
              from public.journal_lines l
              join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
             where l.company_id = p_company_id and l.entry_id = any (v_hid) and l.account_id = any (v_ids)
               and l.branch_id = any (v_a.o_branches) and l.entry_date >= v_a.o_from and l.entry_date <= v_a.o_to
               and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
                    or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                                    where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive))
             group by l.entry_date, l.account_id, a.code, l.branch_id, l.currency) g;
    if v_a.o_after_date is not null then
      select coalesce(sum(g.debit - g.credit), 0), coalesce(sum(g.cs), 0) into v_hcur, v_hccur
        from jsonb_to_recordset(v_agg) as g(entry_date date, rn int, debit numeric, credit numeric, cs numeric)
       where (g.entry_date, v_lbl, g.rn) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line);
    end if;
  end if;

  -- query 1: opening before `from`, the whole range, and everything up to the cursor
  select coalesce(sum(l.debit - l.credit) filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(l.debit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.credit) filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(l.debit - l.credit) filter (where l.entry_date >= v_a.o_from
                    and not (l.entry_id = any (v_hid))   -- T5-8b
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date < v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from), 0),
         coalesce(sum(case when l.debit > 0 then l.amount_currency else - l.amount_currency end)
                    filter (where l.entry_date >= v_a.o_from
                    and not (l.entry_id = any (v_hid))   -- T5-8b
                    and (l.entry_date, e.number, l.line_no) <= (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)), 0)
    into v_pre, v_dr, v_cr, v_cursor, v_cpre, v_crng, v_ccur
    from public.journal_lines l
    join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
   where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
     and l.entry_date <= v_a.o_to
     and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
          or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive));

  v_open := v_pre + v_cursor + v_hcur;     -- T5-8b
  v_copen := v_cpre + v_ccur + v_hccur;    -- T5-8b

  -- query 2: the page (one probe row more than the limit tells whether there is a next page)
  -- T5-8b: the page is the visible lines (without the hidden ones) and the aggregated lines, each side limited, then merged by the key
  with p as (
   select u.* from (
   (select l.entry_id, e.number, l.entry_date, l.line_no, l.account_id, a.code, l.branch_id, e.source_type,
           e.description, l.memo, l.party_type, l.party_id, l.currency, l.amount_currency, l.debit, l.credit,
           l.counterparty_branch_id,
           case when l.debit > 0 then l.amount_currency else - l.amount_currency end as cs,
           false as agg   -- T5-8b
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
      join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
     where l.company_id = p_company_id and l.account_id = any (v_ids) and l.branch_id = any (v_a.o_branches)
       and l.entry_date >= v_a.o_from and l.entry_date <= v_a.o_to
       and (not (select private.report_scope_restricted(p_company_id, v_a.o_branches, null, v_a.o_to, v_ids, null, false))
            or not exists (select 1 from public.journal_lines c join public.accounts ca on ca.company_id = c.company_id and ca.id = c.account_id
                      where c.company_id = l.company_id and c.entry_id = l.entry_id and ca.is_cost_sensitive))
       and not (l.entry_id = any (v_hid))   -- T5-8b
       and (v_a.o_after_date is null
            or (l.entry_date, e.number, l.line_no) > (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line))
     order by l.entry_date, e.number, l.line_no
     limit v_a.o_limit + 1)
   union all   -- T5-8b: the aggregated lines «رواتب وسلف» (no entry, number, memo or party)
   (select null::uuid, v_lbl, g.entry_date, g.rn, g.account_id, g.code, g.branch_id, 'payroll_cash'::text,
           v_lbl, null::text, null::text, null::uuid, g.currency, g.cs, g.debit, g.credit,   -- fix round 1 (m3): the NET in the currency
           null::uuid, g.cs, true
      from jsonb_to_recordset(v_agg) as g(entry_date date, rn int, account_id uuid, code text, branch_id uuid, currency text,
                                          debit numeric, credit numeric, cs numeric)
     where v_a.o_after_date is null or (g.entry_date, v_lbl, g.rn) > (v_a.o_after_date, v_a.o_after_no, v_a.o_after_line)
     order by g.entry_date, g.rn
     limit v_a.o_limit + 1)) u
   order by u.entry_date, u.number, u.line_no
   limit v_a.o_limit + 1),
  w as (
    select p.*, row_number() over (order by p.entry_date, p.number, p.line_no) as rn,
           sum(p.debit - p.credit) over (order by p.entry_date, p.number, p.line_no) as run,
           sum(p.cs) over (order by p.entry_date, p.number, p.line_no) as crun
      from p)
  select coalesce(jsonb_agg(jsonb_build_object(
           'entry_id', t.entry_id, 'number', case when t.agg then null else t.number end, 'entry_date', t.entry_date, 'line_no', t.line_no,   -- T5-8b
           'account_id', t.account_id, 'account_code', t.code, 'branch_id', t.branch_id,
           'source_type', t.source_type, 'description', t.description, 'memo', t.memo,
           'party_type', t.party_type, 'party_id', t.party_id, 'currency', t.currency,
           'amount_currency', t.amount_currency, 'debit', t.debit, 'credit', t.credit,
           'balance', v_sg * (v_open + t.run), 'counterparty_branch_id', t.counterparty_branch_id)
           || case when v_cur then jsonb_build_object('balance_currency', v_sg * (v_copen + t.crun)) else '{}'::jsonb end
           || case when t.agg then jsonb_build_object('aggregated', true) else '{}'::jsonb end   -- T5-8b
           order by t.rn) filter (where t.rn <= v_a.o_limit), '[]'::jsonb),
         coalesce(sum(t.debit - t.credit) filter (where t.rn <= v_a.o_limit), 0),
         coalesce(sum(t.cs) filter (where t.rn <= v_a.o_limit), 0),
         case when count(*) > v_a.o_limit
              then (select jsonb_build_object('entry_date', x.entry_date, 'number', x.number, 'line_no', x.line_no)
                      from w x where x.rn = v_a.o_limit) end
    into v_rows, v_pnet, v_pcs, v_next
    from w t;

  v_res := jsonb_build_object(
    'from', v_a.o_from, 'to', v_a.o_to, 'limit', v_a.o_limit,
    'account', jsonb_build_object('id', v_acc.id, 'code', v_acc.code, 'name_ar', v_acc.name_ar, 'name_en', v_acc.name_en,
                                  'type', v_acc.type, 'is_group', v_acc.is_group),
    'opening_balance', v_sg * v_open,
    'closing_balance', v_sg * (v_open + v_pnet),
    'rows', v_rows,
    'next', v_next,
    'totals', jsonb_build_object('opening', v_sg * v_pre, 'debit', v_dr, 'credit', v_cr, 'closing', v_sg * (v_pre + v_dr - v_cr)));
  if v_omit then
    v_res := v_res || jsonb_build_object('restricted_lines_omitted', true);
  end if;
  if v_cur then
    v_res := v_res || jsonb_build_object('currency', v_acc.currency,
                                         'opening_balance_currency', v_sg * v_copen,
                                         'closing_balance_currency', v_sg * (v_copen + v_pcs))
                   || jsonb_build_object('totals', v_res -> 'totals' || jsonb_build_object(
                        'opening_currency', v_sg * v_cpre, 'closing_currency', v_sg * (v_cpre + v_crng)));
  end if;
  return v_res;
end $$;
revoke execute on function public.report_general_ledger(uuid, jsonb) from public, anon;
grant execute on function public.report_general_ledger(uuid, jsonb) to authenticated;
