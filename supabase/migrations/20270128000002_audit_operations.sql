-- T014-5: the audit log as operations: one item per thing somebody did, instead of one per table row; and purchase figures hidden in it from who may not see cost.
-- Decisions (owner, 26 Dec 2026):
--  A. An operation = the rows of one transaction = one call of the app: they share occurred_at (the column's default, now(), the transaction's start to the
--     microsecond; private.audit_trigger and private.audit_event, the only writers, never set it) and the user. No column is added.
--  B. Same function, same signature. {"view": "operations"} asks for operations; without it the answer is what it was (the app of today between the apply and
--     the deploy), but for D. Filters of the new view: table_name (the document of the operation), number (a part of a document number), user_id, from, to,
--     limit (operations a page) and cursor. `action` and `record_id` are refused with it.
--     item: {id, occurred_at, user_id, member_id, approved_by, branch_id, terminal_id, action, table_name, record_id, document_number, data (the event's facts),
--     old_data and new_data (the record before and after the whole call), notes, also, documents (five at most), documents_count, first_id}.
--  C. HIDING FIRST, GROUPING AFTER: the statement that decides what a caller may read is the one text both views run; the new view folds the rows it gave and
--     never looks at another. What leads is chosen among them: an event of the business, else the change of a main table. Rows of other tables (lines, moves,
--     balances) never lead. The cursor names an operation by its moment and its lowest row in the log, so one larger than a reading (4,000 rows) is given once.
--  D. What a reader without a right gets of a document that right shows, in BOTH views (security review of 26 Dec: lists of what is hidden and of what may stay, no
--     list of keys to remove):
--       c_hidden: the main documents hidden by a missing right (purchases and suppliers' openings; payroll; advances; a restricted opening). NOTHING of an operation
--         that holds a row of one is listed: not its entry, its stock, its batches or its count.
--       c_supplier: all that stays of a supplier's voucher, its events and its entry without inventory.cost.view: who, when, from where, the payment's own amount and
--         currency. No rate is among them: the amount is in the box's own currency, and a rate or a difference beside it gives the invoice away.
--       c_customer: an allocation, a payment or an attachment of any other document is a supplier's and is not listed; nor is a supplier's line of an entry.
--     So a member who posts vouchers and reads the log cannot work out from it what a supplier is owed. The search by number and by kind looks only at what he may
--     read: a hidden number answers, and takes, what a number that was never given does.
--  E. A till's sign of life (last_seen_at, last_sync_at) and an invitation's own marks are nobody's operation: the new view leaves them out.
--  F. plan_cache_mode = force_custom_plan, on the function alone: every filter and right is a parameter that is usually absent, and a plan made for any value cannot
--     drop the absent ones. From the sixth call of a session PostgreSQL would take such a plan (sessions are reused): 9 to 40 s instead of 12 to 39 ms for a reader
--     without a right in a company of 6,000 purchases. Planning again costs some milliseconds a call.
-- Redefined, same owner, security and grants: public.audit_log_list (its additions between the marks T14-5, scripts/__tests__/t14-audit-bodies.test.mjs).
-- New: three indexes: one member's page and the search of a number do not walk the whole log (1,640 and 1,710 ms on a year of 1.2 million rows without
-- them), and whether an operation holds a hidden document is asked of the few rows of such documents. They are the only change to the table.
set local lock_timeout = '5s';

create index log_company_user_idx on audit.log (company_id, user_id, occurred_at desc, id desc);
create index log_company_number_idx on audit.log (company_id, occurred_at desc) include (document_number, table_name, action, record_id, user_id, id) where document_number is not null;
create index log_company_hidden_idx on audit.log (company_id, (occurred_at - timestamptz '2000-01-01 00:00:00+00'), table_name) include (user_id) where table_name in ('purchase_orders', 'purchase_order_lines', 'purchase_invoices', 'purchase_invoice_lines', 'purchase_invoice_extra_costs', 'purchase_returns', 'purchase_return_lines', 'supplier_openings', 'supplier_opening_lines', 'payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines', 'employee_advances', 'advance_installments', 'opening_import_batches');

-- ================================================================ public.audit_log_list (latest earlier body: 20270123000002_customer_fields.sql)
create or replace function public.audit_log_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''/*T14-5>*/ set plan_cache_mode = 'force_custom_plan'/*<T14-5*/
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
  v_idn boolean;    -- M4
  v_cnid boolean;   -- M5
  v_bank boolean;   -- M6 (merged wave 2 after M5's v_cnid)
/*T9-A>*/  v_ect boolean;/*<T9-A*/
/*T14-5>*/  -- WHAT IS HIDDEN AS A MAIN DOCUMENT, by the right that shows it. An operation (one moment, one user) that holds a row of one of these tables is a call that
  -- made or changed such a document: without the right the reader gets nothing of it, in either view. A row that is hidden beside a document he may read
  -- (an allocation, a salary in an import of employees, a bank account, the pay components a new company
  -- begins with) is not here: it has its own condition in the statement
  c_hidden constant jsonb := '{
    "inventory.cost.view": ["purchase_orders", "purchase_order_lines", "purchase_invoices", "purchase_invoice_lines", "purchase_invoice_extra_costs",
                            "purchase_returns", "purchase_return_lines", "supplier_openings", "supplier_opening_lines"],
    "hr.payroll.view":     ["payroll_runs", "payroll_lines", "payroll_adjustments", "payroll_payments", "payroll_payment_lines"],
    "hr.advances.manage":  ["employee_advances", "advance_installments"],
    "accounting.opening of a restricted opening": ["opening_import_batches"]}';
  -- WHAT IS LEFT OF A SUPPLIER'S VOUCHER (its rows, its events, its entry) without inventory.cost.view: who, when, from where and the payment's own amount.
  -- Every other key is removed: what it settled, how many documents, a rate, a difference, a discount, a yes to a surplus or a note may tell what is owed
  c_supplier constant text[] := array['id', 'company_id', 'branch_id', 'type', 'status', 'was', 'number', 'voucher_date', 'entry_date', 'cash_account_id', 'to_cash_account_id',
    'cash_account_name', 'party_type', 'party_id', 'supplier_id', 'party_snapshot', 'amount', 'currency', 'created_at', 'created_by', 'updated_at', 'updated_by', 'posted_at', 'posted_by',
    'cancelled_at', 'cancelled_by', 'cancel_reason', 'reason'];
  -- the documents of customers: an allocation, a payment or an attachment of any other kind is a supplier's
  c_supplier_line constant jsonpath := '$[*].party_type ? (@ != null && @ != "customer" && @ != "employee")';
  c_customer constant text[] := array['sales_invoice', 'sales_return', 'sales_quote', 'customer_debit'];
  -- the tables whose rows have a condition of their own in the statement
  c_beside constant text[] := array['employee_salary', 'employee_components', 'pay_components', 'employee_identity', 'employee_contact', 'supplier_bank', 'document_attachments'];
  v_no text[] := '{}';       -- the tables of c_hidden this reader may not read
  v_noopen boolean := false;
  v_opened timestamptz[] := '{}';   -- the moments a hidden opening was applied
  v_ces uuid[] := '{}';      -- the entries that carry cost
  v_after_at timestamptz; v_after_id bigint;   -- the last operation of the page before
  v_ops boolean := false;    -- the view of operations: one item per transaction
  v_cap int; v_type text; v_num text; v_at timestamptz[]; v_edge timestamptz; v_whole boolean; v_fold jsonb; v_out jsonb := '[]'::jsonb;
  c_events constant text[] := array['insert', 'update', 'delete'];
  -- events that never lead: a note on the operation they belong to, or a step inside it
  c_aside constant text[] := array['negative_cash_confirmed', 'approval_used', 'approval_issued', 'sync_issue_superseded', 'payroll_advance_convert',
                                   'attendance_import_rows'];
  -- events that lead over the documents made in the same call
  c_whole constant text[] := array['import_customers_apply', 'import_suppliers_apply', 'import_items_apply', 'import_employees_apply', 'attendance_import',
                                   'pos_sync_after_expiry', 'sync_issue_resolve', 'purchase_order_from_shortages'];
  -- tables whose plain change is an operation when no event leads, the first one of the call first; any other table never leads
  c_main constant text[] := array['companies', 'branches', 'warehouses', 'company_members', 'member_branches', 'company_role_overrides', 'pos_terminals',
    'subscription_events', 'company_credit_movements', 'vouchers', 'journal_entries', 'exchange_rates', 'fiscal_years', 'fiscal_periods', 'cash_accounts', 'accounts',
    'account_mappings', 'taxes', 'opening_import_batches', 'items', 'item_prices', 'branch_item_prices', 'item_units', 'item_barcodes', 'item_warehouse_settings', 'batches',
    'item_categories', 'units', 'price_lists', 'stock_voucher_reasons', 'customers', 'customer_branches', 'party_categories', 'sales_invoices', 'sales_invoice_deliveries',
    'suppliers', 'supplier_bank', 'employees', 'employee_salary', 'employee_components', 'employee_identity', 'employee_contact', 'employee_advances', 'departments',
    'pay_components', 'hr_settings', 'leave_types', 'leave_balances', 'document_attachments', 'import_jobs', 'sync_issues'];
  -- a till's sign of life and an invitation's own marks: a change of these alone is nobody's operation
  c_beat constant text[] := array['last_seen_at', 'last_sync_at', 'first_seen_at', 'invite_opened_at', 'invite_code_at', 'invite_proved_at', 'updated_at'];/*<T14-5*/
begin
  perform private.authorize(p_company_id, 'audit.view', null, false);
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_pay := private.has_permission(p_company_id, 'hr.payroll.view');                            -- T5-7
  v_adv := v_pay or private.has_permission(p_company_id, 'hr.advances.manage');                -- T5-7
  v_hid := private.hr_cash_hidden_ids(p_company_id);                                           -- T5-8b
  v_idn := private.has_permission(p_company_id, 'hr.employees.manage');                        -- M4
  v_cnid := private.has_permission(p_company_id, 'sales.customers.manage');                    -- M5
  v_bank := private.has_permission(p_company_id, 'purchases.suppliers.manage')                 -- M6 (merged wave 2)
            or private.has_permission(p_company_id, 'purchases.payment.post');
/*T9-A>*/  v_ect := v_pay or v_idn or private.has_permission(p_company_id, 'hr.view');/*<T9-A*/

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
/*T14-5>*/    v_field := 'view';
    if coalesce(v_f ->> 'view', 'operations') <> 'operations' then raise exception 'x'; end if;
    v_ops := coalesce(v_f ->> 'view', '') = 'operations';
    if v_ops then
      v_field := 'action';    if v_action is not null then raise exception 'x'; end if;
      v_field := 'record_id'; if v_record is not null then raise exception 'x'; end if;
      v_field := 'number';    v_num := upper(nullif(btrim(v_f ->> 'number'), ''));
      if char_length(v_num) > 60 then raise exception 'x'; end if;
    end if;/*<T14-5*/
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', v_field, 'code', 'invalid')))::text;
  end;

/*T14-5>*/  v_noopen := private.opening_cost_restricted(p_company_id);
  v_no := array(select jsonb_array_elements_text(h.value) from jsonb_each(c_hidden) h
                 where case h.key when 'inventory.cost.view' then not v_cost when 'hr.payroll.view' then not v_pay when 'hr.advances.manage' then not v_adv else v_noopen end);
  if v_noopen then
    v_opened := array(select x.occurred_at from public.journal_entries e join audit.log x on x.company_id = e.company_id and x.table_name = 'journal_entries' and x.record_id = e.id
                       where e.company_id = p_company_id and e.source_type = 'opening' and x.action = 'opening_apply');
  end if;
  -- a kind he may not read is answered as one that has no rows, without looking for any
  if v_table = any (v_no) or not v_pay and v_table in ('employee_salary', 'employee_components', 'pay_components') then
    return case when v_ops then '{"view": "operations"}'::jsonb else '{}'::jsonb end || jsonb_build_object('items', '[]'::jsonb, 'next_cursor', null);
  end if;
  if v_ops then
    v_cap := v_limit; v_limit := 800; v_type := v_table; v_table := null;
    -- the cursor names an operation by its moment and its lowest row; its moment is read again (another user may share it), and what was given is left out below
    v_after_at := v_cur_at; v_after_id := v_cur_id; v_cur_id := 9223372036854775807;
    if not v_cost and (v_num is not null or v_type is not null) then
      v_ces := array(select distinct jl.entry_id from public.journal_lines jl
                      where jl.company_id = p_company_id
                        and jl.account_id in (select a.id from public.accounts a where a.company_id = p_company_id and a.is_cost_sensitive));
    end if;
  end if;
  loop
    if v_ops and (v_type is not null or v_num is not null) then
      -- the moments that answer, the latest first. HIDING BEFORE SEARCHING: a row he may not read is not looked at for its number, so a hidden number costs and
      -- answers what one that was never given does. For a kind: only where a row of it leads
      v_at := array(
        select c.at
          from (select l.occurred_at as at, l.user_id as u, min(case when l.action = any (c_aside) then null
                       when l.action = any (c_whole) then 0
                       when l.action <> all (c_events) then case when l.table_name = 'journal_entries' then case l.action when 'reverse' then 3 else 4 end
                                                            when l.action in ('post', 'cancel') then 2 else 1 end
                       else 10 + array_position(c_main, l.table_name) end) as rk
                  from audit.log l
                 where l.company_id = p_company_id
                   and l.table_name <> all (v_no)
                   and (v_cost or l.table_name <> 'journal_entries' or l.record_id <> all (v_ces))
                   and (v_type is null or l.table_name = v_type and not (l.action = 'update' and l.table_name in ('pos_terminals', 'company_members') and l.old_data - c_beat = l.new_data - c_beat))
                   and (v_num is null or strpos(upper(l.document_number), v_num) > 0)
                   and (v_cost or l.table_name <> 'document_attachments'
                        or exists (select 1 from audit.log d where d.company_id = p_company_id and d.id = l.id and coalesce(d.new_data, d.old_data) ->> 'document_type' = any (c_customer)))
                   and (v_user is null or l.user_id = v_user)
                   and (v_from is null or l.occurred_at >= v_from)
                   and (v_to is null or l.occurred_at <= v_to)
                   and (v_cur_at is null or (l.occurred_at, l.id) < (v_cur_at, v_cur_id))
                 group by l.occurred_at, l.user_id) c
         where not exists (select 1 from audit.log x
                 where x.company_id = p_company_id and (x.occurred_at - timestamptz '2000-01-01 00:00:00+00') = (c.at - timestamptz '2000-01-01 00:00:00+00') and x.user_id is not distinct from c.u and x.table_name = any (v_no)
                   and x.table_name in ('purchase_orders', 'purchase_order_lines', 'purchase_invoices', 'purchase_invoice_lines', 'purchase_invoice_extra_costs', 'purchase_returns', 'purchase_return_lines', 'supplier_openings', 'supplier_opening_lines', 'payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines', 'employee_advances', 'advance_installments', 'opening_import_batches'))
           and (v_type is null or c.rk <= 1
                or c.rk is not null and not exists (select 1 from audit.log b where b.company_id = p_company_id and b.occurred_at = c.at and b.user_id is not distinct from c.u
                                                                               -- a row that leads instead is one he reads: not a sign of life, not an entry or a voucher hidden from him
                                                                               -- (of the kinds that are hidden beside others none is counted: the statement below decides)
                                                                               and not (b.action = 'update' and b.table_name in ('pos_terminals', 'company_members') and b.old_data - c_beat = b.new_data - c_beat)
                                                                               and b.table_name <> all (c_beside)
                                                                               and (b.table_name not in ('vouchers', 'journal_entries') or b.record_id <> all (v_hid))
                                                                               and (v_cost or b.table_name <> 'journal_entries' or b.record_id <> all (v_ces))
                                                                               and case when b.action = any (c_aside) then null
                       when b.action = any (c_whole) then 0
                       when b.action <> all (c_events) then case when b.table_name = 'journal_entries' then case b.action when 'reverse' then 3 else 4 end
                                                            when b.action in ('post', 'cancel') then 2 else 1 end
                       else 10 + array_position(c_main, b.table_name) end < c.rk))
         order by c.at desc limit 100);
      exit when cardinality(v_at) = 0;
    end if;/*<T14-5*/
  -- M5 (decision H): a row of customers is listed as before, but its images carry national_id only for a caller who may read it
  -- (customer_national_id's rule: sales.customers.manage and the customer visible to the caller now); for anyone else the key is removed
  select coalesce(jsonb_agg(to_jsonb(t)
                            || case when t.table_name = 'customers' and (t.old_data ? 'national_id' or t.new_data ? 'national_id'/*T9-A>*/ or t.old_data ? 'passport_no' or t.new_data ? 'passport_no'/*<T9-A*/)
                                         and not (v_cnid and private.customer_visible(p_company_id, t.record_id))
                                    then jsonb_build_object('old_data', t.old_data - 'national_id'/*T9-A>*/ - 'passport_no'/*<T9-A*/, 'new_data', t.new_data - 'national_id'/*T9-A>*/ - 'passport_no'/*<T9-A*/)
                                    else '{}'::jsonb end
/*T14-5>*/                            -- the lines a draft entry holds: hidden with a supplier's line among them, as that line is in journal_lines (any party but these two is a supplier's)
                            || case when not v_cost and t.table_name = 'journal_entries' and (jsonb_path_exists(coalesce(t.old_data -> 'draft_lines', '[]'), c_supplier_line) or jsonb_path_exists(coalesce(t.new_data -> 'draft_lines', '[]'), c_supplier_line))
                                    then jsonb_build_object('old_data', t.old_data - 'draft_lines', 'new_data', t.new_data - 'draft_lines') else '{}'::jsonb end
                            -- a supplier's voucher, its events, its entry and their undoing: only the keys of c_supplier
                            -- (either image may be the supplier's: a draft can change its party; an event that is not known to be another party's is reduced too)
                            || case when not v_cost and case when t.table_name = 'vouchers' and t.action = any (c_events) then
                                                                  'supplier' in (coalesce(t.old_data ->> 'party_type', ''), coalesce(t.new_data ->> 'party_type', ''))
                                                             when t.table_name = 'vouchers' then
                                                                  not exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.id = t.record_id and v.party_type is distinct from 'supplier')
                                                             when t.table_name in ('journal_entries', 'journal_lines') then
                                                                  exists (select 1 from (select case t.table_name when 'journal_entries' then t.record_id
                                                                                                else (coalesce(t.new_data, t.old_data) ->> 'entry_id')::uuid end as id) e
                                                                           where exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.journal_entry_id = e.id and v.party_type = 'supplier')
                                                                              or exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.reversal_entry_id = e.id and v.party_type = 'supplier'))
                                                             else false end
                                    then (select jsonb_build_object('old_data', jsonb_object_agg(k.key, t.old_data -> k.key) filter (where t.old_data ? k.key),
                                                                    'new_data', coalesce(jsonb_object_agg(k.key, t.new_data -> k.key) filter (where t.new_data ? k.key),
                                                                                         case when t.new_data is not null then '{}'::jsonb end))
                                            from unnest(c_supplier) k(key))
                                    else '{}'::jsonb end/*<T14-5*/
                            order by t.occurred_at desc, t.id desc), '[]'::jsonb), count(*)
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
             -- M4: an employee's identity (its row images carry the document and insurance numbers) only with hr.employees.manage, and
             -- only for an employee of the caller's branches (the employee's current branch: the rule of the table's own policy)
             and (l.table_name <> 'employee_identity'
                  or (v_idn and exists (select 1 from public.employees e
                                         where e.company_id = p_company_id
                                           and e.id = (coalesce(l.new_data, l.old_data) ->> 'employee_id')::uuid
                                           and private.can_access_branch(e.company_id, e.branch_id))))
             -- M6: a supplier's bank data (its row images carry the account numbers) only with purchases.suppliers.manage or
             -- purchases.payment.post (the table's own rule; suppliers have no branch)
             and (v_bank or l.table_name <> 'supplier_bank')
/*T9-A>*/             -- an employee's e-mail, address and emergency contact: who reads them now (employee_contact_select, 20270123000004), in the
             -- employee's branch
             and (l.table_name <> 'employee_contact'
                  or (v_ect and exists (select 1 from public.employees e
                                         where e.company_id = p_company_id
                                           and e.id = (coalesce(l.new_data, l.old_data) ->> 'employee_id')::uuid
                                           and private.can_access_branch(e.company_id, e.branch_id))))/*<T9-A*/
/*T14-5>*/             -- T14-5: nothing of an operation that holds a hidden main document (c_hidden; the names again are the condition of the index that answers it)
             -- the moment is compared as the time since 2000, the key of that index alone: read through the index of all moments, an operation of 12,000 rows
             -- would read itself once for each of its rows
             and (cardinality(v_no) = 0
                  or not exists (select 1 from audit.log x
                                  where x.company_id = p_company_id and (x.occurred_at - timestamptz '2000-01-01 00:00:00+00') = (l.occurred_at - timestamptz '2000-01-01 00:00:00+00') and x.user_id is not distinct from l.user_id and x.table_name = any (v_no)
                                    and x.table_name in ('purchase_orders', 'purchase_order_lines', 'purchase_invoices', 'purchase_invoice_lines', 'purchase_invoice_extra_costs', 'purchase_returns', 'purchase_return_lines', 'supplier_openings', 'supplier_opening_lines', 'payroll_runs', 'payroll_lines', 'payroll_adjustments', 'payroll_payments', 'payroll_payment_lines', 'employee_advances', 'advance_installments', 'opening_import_batches')))
             and l.occurred_at <> all (v_opened)
             -- beside a document he may read: what a payment settled, a purchase's picture, a supplier's line of an entry (a general opening names him too)
             and (v_cost
                  or not (l.action = 'purchase_order_from_shortages'
                          or (l.table_name in ('document_payments', 'voucher_allocations', 'document_attachments')
                              and coalesce(coalesce(l.new_data, l.old_data) ->> 'document_type', '') <> all (c_customer))
                          or (l.table_name = 'journal_lines' and 'supplier' in (coalesce(l.old_data ->> 'party_type', ''), coalesce(l.new_data ->> 'party_type', '')))))
             and (v_at is null or l.occurred_at = any (v_at))
             and not (v_ops and l.action = 'update' and l.table_name in ('pos_terminals', 'company_members') and l.old_data - c_beat = l.new_data - c_beat)/*<T14-5*/
           order by l.occurred_at desc, l.id desc
           limit v_limit + 1) t;
/*T14-5>*/
    exit when not v_ops;
    -- ---------------------------------------------------------------- operations: only what the statement above gave is folded
    -- one operation = the rows of one transaction = one moment and one user (now() is the transaction's start). The rows come latest first; when more
    -- are left, those of the last moment may be cut, so they wait for the next round. One moment that fills a round is read again with a larger one,
    -- and at 4,000 rows (an import) it is taken as it is: its event is there or it is not an operation of one line
    v_edge := case when v_count > v_limit then (v_rows -> -1 ->> 'occurred_at')::timestamptz end;
    v_whole := v_edge is null or v_edge < (v_rows -> 0 ->> 'occurred_at')::timestamptz;
    if not v_whole and v_limit < 4000 then
      v_limit := 4000;
      continue;
    end if;
    with r as materialized (
      select (e ->> 'id')::bigint as id, (e ->> 'occurred_at')::timestamptz as at, (e ->> 'user_id')::uuid as u, e ->> 'action' as a, e ->> 'table_name' as t,
             e ->> 'record_id' as rid, e ->> 'document_number' as num, e
        from jsonb_array_elements(v_rows) e
       where v_edge is null or not v_whole or (e ->> 'occurred_at')::timestamptz > v_edge),
    k as materialized (
      select r.*, case when r.a = any (c_aside) then null
                       when r.a = any (c_whole) then 0
                       when r.a <> all (c_events) then case when r.t = 'journal_entries' then case r.a when 'reverse' then 3 else 4 end
                                                            when r.a in ('post', 'cancel') then 2 else 1 end
                       else 10 + array_position(c_main, r.t) end as rk
        from r),
    h as (select distinct on (k.at, k.u) k.* from k where k.rk is not null order by k.at, k.u, k.rk, k.id),
    o as (
      select h.at,
             -- the lowest row of the operation in the log, not of the 4,000 read: the cursor must stand below the whole of it
             (select x.id from audit.log x where x.company_id = p_company_id and x.occurred_at = h.at and x.user_id is not distinct from h.u order by x.occurred_at, x.id limit 1) as first_id,
             jsonb_build_object('id', h.id, 'occurred_at', h.e -> 'occurred_at', 'user_id', h.e -> 'user_id', 'member_id', h.e -> 'member_id', 'approved_by', h.e -> 'approved_by',
               'branch_id', h.e -> 'branch_id', 'terminal_id', h.e -> 'terminal_id', 'action', h.a, 'table_name', h.t, 'record_id', h.rid, 'document_number', h.num,
               'data', case when h.a <> all (c_events) then h.e -> 'new_data' end,
               'old_data', (array_agg(g.e -> 'old_data' order by g.id) filter (where g.a = any (c_events) and g.t = h.t and g.rid is not distinct from h.rid))[1],
               'new_data', (array_agg(g.e -> 'new_data' order by g.id desc) filter (where g.a = any (c_events) and g.t = h.t and g.rid is not distinct from h.rid))[1],
               'notes', coalesce(jsonb_agg(jsonb_build_object('action', g.a, 'data', g.e -> 'new_data') order by g.id) filter (where g.a in ('negative_cash_confirmed', 'approval_used')), '[]'::jsonb),
               -- the other plain changes of the same call (a price beside its item, a permission beside another), five at most
               'also', coalesce(jsonb_path_query_array(jsonb_agg(jsonb_build_object('action', g.a, 'table_name', g.t, 'record_id', g.rid, 'old_data', g.e -> 'old_data', 'new_data', g.e -> 'new_data')
                                          order by g.id) filter (where h.t in ('items', 'company_role_overrides', 'company_members', 'item_prices', 'branch_item_prices') and g.rk > 10 and g.id <> h.id
                                                                       and g.t in ('item_prices', 'branch_item_prices', 'company_role_overrides', 'member_branches')), '$[0 to 4]'), '[]'::jsonb),
               'documents', coalesce(jsonb_path_query_array(jsonb_agg(jsonb_build_object('action', g.a, 'table_name', g.t, 'record_id', g.rid, 'document_number', g.num) order by g.id)
                                          filter (where g.rk = 1 and g.rid is distinct from h.rid), '$[0 to 4]'), '[]'::jsonb),
               'documents_count', count(*) filter (where g.rk = 1 and g.rid is distinct from h.rid)) as j
        from h join k g on g.at = h.at and g.u is not distinct from h.u
       group by h.at, h.u, h.id, h.a, h.t, h.rid, h.num, h.e
      having (v_type is null or h.t = v_type or bool_or(g.rk = 1 and g.t = v_type))
         and (v_num is null or bool_or(strpos(upper(g.num), v_num) > 0)))
    select coalesce(jsonb_agg(o.j || jsonb_build_object('first_id', o.first_id) order by o.at desc, o.first_id desc), '[]'::jsonb) into v_fold from o
     where v_after_at is null or (o.at, o.first_id) < (v_after_at, v_after_id);
    v_out := v_out || v_fold;
    exit when jsonb_array_length(v_out) > v_cap;
    if v_edge is not null then
      v_cur_at := v_edge; v_cur_id := case when v_whole then 9223372036854775807 else 0 end;
    elsif cardinality(v_at) = 100 then
      v_cur_at := v_at[100]; v_cur_id := 0;
    else
      exit;
    end if;
    v_limit := 800;
  end loop;
  if v_ops then
    if jsonb_array_length(v_out) > v_cap then
      v_next := jsonb_build_object('occurred_at', v_out -> (v_cap - 1) -> 'occurred_at', 'id', v_out -> (v_cap - 1) -> 'first_id');
      v_out := jsonb_path_query_array(v_out, '$[0 to $n]', jsonb_build_object('n', v_cap - 1));
    end if;
    return jsonb_build_object('view', 'operations', 'items', v_out, 'next_cursor', v_next);
  end if;/*<T14-5*/

  if v_count > v_limit then
    v_rows := v_rows - v_limit;                    -- drop the probe row
    v_next := jsonb_build_object('occurred_at', v_rows -> (v_limit - 1) ->> 'occurred_at',
                                 'id', (v_rows -> (v_limit - 1) ->> 'id')::bigint);
  end if;
  return jsonb_build_object('items', v_rows, 'next_cursor', v_next);
end $$;
