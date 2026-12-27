-- Mizan T014-4: «ألغِ الفاتورة» on the page of a posted sales invoice. The button calls what exists; two functions get what it needs from them.
--  A. cash_checked_post knows one more action, sales_invoice_cancel {invoice_id, reason}: the money paid at the sale leaves the box or the bank it came into, so it
--     is asked about below zero as a cancelled receipt is. Everything after the call (accounts, locks, day, figures, the audit note) is as for the other actions.
--     The entry judged is the reversal of the sale. A draft cancelled, or a sale all on credit, takes nothing out of a box: not asked.
--  B. sales_invoice_cancel refuses the POSTED sale of a till (sales_invoices.origin = 'pos'): IN_USE {reason: 'pos_sale'}, before its other checks. Only a return
--     undoes it: a cancel took it out of the expected cash of an open shift, and left a closed one with figures that hold it. One cancelled before this file
--     stays as it is; nothing here reads or changes it.
-- Still so (T008, decision G): sales_invoice_cancel called by itself asks nothing about the box. It is a warning, not a control.
-- Redefined, same signature, security and grants; what is added stands between the marks T14-4 (scripts/__tests__/t14-invoice-cancel-bodies.test.mjs). No table,
-- column, policy, permission or new function, and no row is written.
set local lock_timeout = '5s';

-- ================================================================ public.cash_checked_post (latest earlier body: 20270128000001_supplier_overpay.sql)
create or replace function public.cash_checked_post(p_company_id uuid, p_action text, p_args jsonb, p_options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzccp$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  -- {key: type}, `?` = may be left out
  v_keys jsonb := case p_action
    when 'voucher_post'          then '{"voucher_id":"uuid"}'/*T14-3>*/::jsonb || '{"confirm_surplus":"number?"}'/*<T14-3*/
    when 'voucher_cancel'        then '{"voucher_id":"uuid","reason":"text"}'
    when 'supplier_payment_post' then '{"payment":"object"}'
    when 'advance_create'        then '{"advance":"object"}'
    when 'payroll_run_pay'       then '{"run_id":"uuid","cash_account_id":"uuid","employee_ids":"uuids?"}'
    when 'purchase_invoice_post' then '{"invoice_id":"uuid","request_id":"uuid"}'
    when 'sales_invoice_post'    then '{"invoice_id":"uuid","approval":"object?"}'
    when 'sales_return_post'     then '{"return":"object","approval":"object?"}'
/*T14-4>*/    when 'sales_invoice_cancel'  then '{"invoice_id":"uuid","reason":"text"}'/*<T14-4*/
    when 'journal_post'          then '{"entry_id":"uuid"}'
    when 'journal_reverse'       then '{"entry_id":"uuid","reason":"text"}'
  end;
  v_errors jsonb := '[]'::jsonb;
  v_opts jsonb := coalesce(p_options, '{}'::jsonb);
  v_ok jsonb := '[]'::jsonb;      -- the accounts confirmed
  v_res jsonb;
  v_ekey text;                    -- the key of the answer that names the entry posted
  v_entry uuid;
  v_out jsonb := '[]'::jsonb;     -- [{key, id, account_id, amount}] of the accounts money left
  v_shown boolean;
  v_audit jsonb := '[]'::jsonb;
  v_day date;                     -- C: the day the balance is read for
  r record;
begin
  perform private.authorize(p_company_id, null);

  -- ---------------------------------------------------------------- the call
  if v_keys is null then
    v_errors := v_errors || jsonb_build_object('field', 'action', 'code', 'unknown');
  elsif jsonb_typeof(p_args) is distinct from 'object' then
    v_errors := v_errors || jsonb_build_object('field', 'args', 'code', 'invalid');
  else
    select v_errors || coalesce(jsonb_agg(jsonb_build_object('field', k, 'code', 'unknown') order by k), '[]'::jsonb) into v_errors
      from jsonb_object_keys(p_args) k where not v_keys ? k;
    for r in select key as k, rtrim(value, '?') as t, value like '%?' as opt, p_args -> key as v from jsonb_each_text(v_keys) order by key loop
      if coalesce(jsonb_typeof(r.v), 'null') = 'null' then
        if not r.opt then v_errors := v_errors || jsonb_build_object('field', r.k, 'code', 'required'); end if;
      elsif not (case r.t when 'uuid' then jsonb_typeof(r.v) = 'string' and (r.v #>> '{}') ~ c_uuid
                          when 'uuids' then jsonb_typeof(r.v) = 'array' and not jsonb_path_exists(r.v, '$[*] ? (@.type() != "string")')
                                            and not exists (select 1 from jsonb_path_query(r.v, '$[*]') e where (e #>> '{}') !~ c_uuid)
                          when 'text' then jsonb_typeof(r.v) = 'string'
/*T14-3>*/                          when 'number' then jsonb_typeof(r.v) = 'number' and (r.v #>> '{}')::numeric >= 0/*<T14-3*/
                          else jsonb_typeof(r.v) = 'object' end) then
        v_errors := v_errors || jsonb_build_object('field', r.k, 'code', 'invalid');
      end if;
    end loop;
  end if;
  if jsonb_typeof(v_opts) <> 'object' then
    v_errors := v_errors || jsonb_build_object('field', 'options', 'code', 'invalid');
  else
    select v_errors || coalesce(jsonb_agg(jsonb_build_object('field', k, 'code', 'unknown') order by k), '[]'::jsonb) into v_errors
      from jsonb_object_keys(v_opts) k where k not in ('confirm_negative_cash', 'accounts');
    if coalesce(jsonb_typeof(v_opts -> 'confirm_negative_cash'), 'null') not in ('null', 'boolean') then
      v_errors := v_errors || jsonb_build_object('field', 'confirm_negative_cash', 'code', 'invalid');
    elsif coalesce(jsonb_typeof(v_opts -> 'accounts'), 'null') = 'null' then
      null;
    elsif jsonb_typeof(v_opts -> 'accounts') <> 'array'
          or exists (select 1 from jsonb_path_query(v_opts, 'strict $.accounts[*]') e
                      where jsonb_typeof(e) <> 'object' or jsonb_typeof(e -> 'cash_account_id') is distinct from 'string'
                         or coalesce(jsonb_typeof(e -> 'balance_after'), 'null') not in ('null', 'number')) then
      v_errors := v_errors || jsonb_build_object('field', 'accounts', 'code', 'invalid');
    elsif v_opts ->> 'confirm_negative_cash' = 'true' then
      v_ok := v_opts -> 'accounts';
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the function itself, and the entry it says it posted
  v_ekey := 'journal_entry_id';
  case p_action
    when 'voucher_post' then
/*T14-3>*/      perform set_config('mizan.supplier_surplus', coalesce(p_args ->> 'confirm_surplus', ''), true);   -- his yes to a supplier's surplus/*<T14-3*/
      v_res := public.voucher_post(p_company_id, (p_args ->> 'voucher_id')::uuid);
/*T14-3>*/      perform set_config('mizan.supplier_surplus', '', true);/*<T14-3*/
    when 'voucher_cancel' then      -- a receipt cancelled gives its money back
      v_res := public.voucher_cancel(p_company_id, (p_args ->> 'voucher_id')::uuid, p_args ->> 'reason');
      v_ekey := 'reversal_entry_id';
    when 'supplier_payment_post' then
      v_res := public.supplier_payment_post(p_company_id, p_args -> 'payment');
    when 'advance_create' then
      v_res := public.advance_create(p_company_id, p_args -> 'advance');
    when 'payroll_run_pay' then
      v_res := public.payroll_run_pay(p_company_id, (p_args ->> 'run_id')::uuid, (p_args ->> 'cash_account_id')::uuid,
                 case when jsonb_typeof(p_args -> 'employee_ids') = 'array'
                      then array(select e::uuid from jsonb_array_elements_text(p_args -> 'employee_ids') e) end);
    when 'purchase_invoice_post' then
      v_res := public.purchase_invoice_post(p_company_id, (p_args ->> 'invoice_id')::uuid, (p_args ->> 'request_id')::uuid);
      v_ekey := 'entry_id';
    when 'sales_invoice_post' then  -- the pounds given back for dollars
      v_res := public.sales_invoice_post(p_company_id, (p_args ->> 'invoice_id')::uuid, nullif(p_args -> 'approval', 'null'::jsonb));
    when 'sales_return_post' then
      v_res := public.sales_return_post(p_company_id, p_args -> 'return', nullif(p_args -> 'approval', 'null'::jsonb));
/*T14-4>*/    when 'sales_invoice_cancel' then  -- what was paid at the sale goes back
      v_res := public.sales_invoice_cancel(p_company_id, (p_args ->> 'invoice_id')::uuid, p_args ->> 'reason');
      v_ekey := 'reversal_entry_id';/*<T14-4*/
    when 'journal_post' then        -- the entry itself
      v_res := public.journal_post(p_company_id, (p_args ->> 'entry_id')::uuid);
      v_ekey := 'id';
    when 'journal_reverse' then     -- the entry that reverses
      v_res := public.journal_reverse(p_company_id, (p_args ->> 'entry_id')::uuid, p_args ->> 'reason');
      v_ekey := 'id';
  end case;
  if not v_res ? v_ekey then
    raise exception using errcode = 'XX000', message = format('cash_checked_post: %s answered without %s', p_action, v_ekey);
  end if;
  v_entry := (v_res ->> v_ekey)::uuid;
  -- posted by an earlier call, or nothing posted (a draft voucher cancelled, a payroll whose corrections left nothing to pay)
  if v_entry is null or coalesce((v_res ->> 'replayed')::boolean, false) then
    return v_res;
  end if;

  -- ---------------------------------------------------------------- the accounts money left, locked in the order of their keys
  select coalesce(jsonb_agg(jsonb_build_object('key', hashtextextended('cash_checked_post:' || x.account_id::text, 0)::text,
                                               'id', x.id, 'account_id', x.account_id, 'amount', x.amount)), '[]'::jsonb) into v_out
    from (select c.id, c.account_id,
                 sum(case when c.currency = 'SDG' then l.credit - l.debit when l.credit > 0 then l.amount_currency else - l.amount_currency end) as amount
            from public.journal_lines l
            join public.cash_accounts c on c.company_id = l.company_id and c.account_id = l.account_id
           where l.company_id = p_company_id and l.entry_id = v_entry
           group by c.id, c.account_id) x
   where x.amount > 0;
  for r in select (e ->> 'key')::bigint as key from jsonb_array_elements(v_out) e order by 1 loop
    perform pg_advisory_xact_lock(r.key);
  end loop;

  select greatest((now() at time zone c.timezone)::date, e.entry_date) into v_day
    from public.companies c join public.journal_entries e on e.company_id = c.id and e.id = v_entry where c.id = p_company_id;

  -- ---------------------------------------------------------------- what is left in each: a new statement for each, after every lock
  for r in select c.id, c.account_id, c.branch_id, c.name, c.kind, c.currency, (e ->> 'amount')::numeric as amount
             from jsonb_array_elements(v_out) e join public.cash_accounts c on c.company_id = p_company_id and c.id = (e ->> 'id')::uuid
            order by c.name, c.id loop
    declare
      v_after numeric;
    begin
      select coalesce(sum(case when r.currency = 'SDG' then l.debit - l.credit when l.debit > 0 then l.amount_currency else - l.amount_currency end), 0)
        into v_after
        from public.journal_lines l where l.company_id = p_company_id and l.account_id = r.account_id and l.entry_date <= v_day;
      continue when v_after >= 0;
      v_shown := private.has_permission(p_company_id, 'reports.profit.view') and private.can_access_branch(p_company_id, r.branch_id)
                 and not private.report_scope_restricted(p_company_id, array[r.branch_id], null, v_day, array[r.account_id], null, false);
      if exists (select 1 from jsonb_array_elements(v_ok) o
                  where o ->> 'cash_account_id' = r.id::text and (not v_shown or (o ->> 'balance_after')::numeric <= v_after)) then
        v_audit := v_audit || jsonb_build_object('action', p_action, 'cash_account_id', r.id, 'cash_account_name', r.name, 'currency', r.currency,
                                                 'balance_before', v_after + r.amount, 'amount', r.amount, 'balance_after', v_after);
      else
        v_errors := v_errors || (jsonb_build_object('field', 'cash_account_id', 'code', 'balance_negative', 'cash_account_id', r.id, 'name', r.name,
                                                    'kind', r.kind, 'currency', r.currency)
          || case when v_shown then jsonb_build_object('balance_before', v_after + r.amount, 'amount', r.amount, 'balance_after', v_after) else '{}'::jsonb end);
      end if;
    end;
  end loop;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  perform private.audit_event(p_company_id, 'negative_cash_confirmed', 'journal_entries', v_entry, e.number,
                              a.x || jsonb_build_object('source_type', e.source_type, 'source_id', e.source_id))
     from jsonb_array_elements(v_audit) a(x) join public.journal_entries e on e.company_id = p_company_id and e.id = v_entry;
  return v_res;
end $mzccp$;

-- ================================================================ public.sales_invoice_cancel (latest earlier body: 20270126000007_sales_delivery.sql)
create or replace function public.sales_invoice_cancel(p_company_id uuid, p_invoice_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzsi_cancel$
declare
  v_uid uuid := auth.uid();
  v_pre public.sales_invoices%rowtype;
  v_doc public.sales_invoices%rowtype;
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_tz text;
  v_today date;
  v_at timestamptz := now();
  v_items uuid[];
  r record;
  v_rev uuid;
  v_crev uuid;
begin
  perform private.authorize(p_company_id, 'sales.invoice.cancel');
  select * into v_pre from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'sales.invoice.cancel', v_pre.branch_id);
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select * into v_doc from public.sales_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id then
    perform private.authorize(p_company_id, 'sales.invoice.cancel', v_doc.branch_id);
  end if;
  if v_doc.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;

  if v_doc.status = 'posted' then
/*T14-4>*/    if v_doc.origin = 'pos' then      -- a till's sale: its shift counts it and the device printed it; it is undone by a return
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'pos_sale')::text;
    end if;/*<T14-4*/
    if v_reason is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
    end if;
    if exists (select 1 from public.sales_returns x where x.company_id = p_company_id and x.original_invoice_id = v_doc.id) then   -- T004 Task 3
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
    end if;
    if exists (select 1 from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
                where va.company_id = p_company_id and va.document_type = 'sales_invoice' and va.document_id = v_doc.id and v.status = 'posted') then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements')::text;
    end if;
/*T12>*/    if exists (select 1 from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_doc.id and s.delivered_qty > 0) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_deliveries')::text;
    end if;/*<T12*/
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    select array_agg(distinct m.item_id) into v_items from public.stock_moves m
/*T12 was "     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id;"*/     where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id;
    v_items := v_items || array(select s.item_id from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_doc.id);/*<T12*/
    perform private.lock_items(v_items);
    perform private.assert_period_open(p_company_id, v_today);
    -- the stock back, move for move, at exactly the cost that left (the engine returns the batches of the sale)
    for r in select m.item_id, m.batch_id, m.source_line_id, - m.qty as qty, - k.cost_amount as amt/*T12>*/, m.warehouse_id/*<T12*/
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'sales_invoice' and m.source_id = v_doc.id and m.move_type = 'sale'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      perform /*T12 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, r.qty, null,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, r.warehouse_id, r.item_id, r.batch_id, r.qty, null,/*<T12*/
                'sale_return', 'sales_invoice', v_doc.id, r.source_line_id, v_at, r.amt);
    end loop;
/*T12>*/    -- a later delivery: nothing left, so everything is released, at exactly what it was booked at
    for r in select s.line_id, s.reserved_qty from public.sales_line_reservations s where s.company_id = p_company_id and s.invoice_id = v_doc.id and s.reserved_qty > 0 order by s.item_id, s.line_id loop
      perform private.reservation_move(p_company_id, r.line_id, 'release', r.reserved_qty, 'sales_invoice', v_doc.id, r.line_id, v_at);
    end loop;
    perform private.delivery_state_refresh(p_company_id, v_doc.id);
    update public.delivery_notes n set status = 'reversed', reversed_at = v_at, reversed_by = v_uid, reverse_date = v_today, reverse_reason = v_reason
     where n.company_id = p_company_id and n.invoice_id = v_doc.id and n.kind = 'immediate' and n.status = 'posted';/*<T12*/
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);
    if v_doc.cogs_entry_id is not null then
      v_crev := private.reverse_journal(p_company_id, v_doc.cogs_entry_id, v_today, v_reason);
    end if;
  end if;

  update public.sales_invoices i
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = v_at, cancelled_by = v_uid, reversal_entry_id = v_rev, cogs_reversal_entry_id = v_crev, draft_payments = null,
         updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = v_doc.status
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'cancelled')::text;
  end if;
  perform private.audit_event(p_company_id, 'sales_invoice_cancel', 'sales_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was_posted', v_rev is not null, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzsi_cancel$;
