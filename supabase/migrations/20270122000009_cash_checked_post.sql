-- Mizan T008-1: a warning before a document takes a cash box or a bank account below zero (the owner's decision: warn and allow).
--
-- Decisions
--   A. ONE new function around the ones that post, and NOT ONE existing function is touched: cash_checked_post(company, action, args, options).
--      `action` is the name of an existing public function, from the closed list below; `args` holds its own arguments under their names without
--      the p_ (an unknown action, an unknown or missing key, an id that is no uuid: VALIDATION_FAILED). The function is called as it is, so its
--      permission, second factor, branch, request id, expected version, approval and audit rules are its own; no SQL is built from the input.
--   B. Then, in the same transaction: the cash and bank accounts that the entry it posted took money out of (its lines, net, in the account's
--      own currency), locked in one order, and each one's posted balance read in a statement that starts after the locks are held: one who waited
--      for another payer sees what that payer took. A balance below zero is refused, unless confirmed, with VALIDATION_FAILED and one error per
--      account: {field: 'cash_account_id', code: 'balance_negative', cash_account_id, name, kind, currency, balance_before, amount, balance_after}.
--      The refusal undoes the posting whole: the request id is not used up, the draft and an approval's token are as they were.
--   C. The balance is the ledger's of that account on the company's today or on the entry's own date, whichever is later: the lines dated up to
--      that day, today as report_cash_movement takes it (the company's time zone). Money dated ahead has not come in and does not cover a payment
--      of today; a payment dated ahead counts what is in by its day; one dated back is judged by today's balance. So for an entry of today or
--      earlier `balance_before` is what the cash screen shows. A payment already posted for a later day is not counted either: it was judged on
--      its own day when it was posted. An account already below zero is warned of again at each payment.
--   D. options {confirm_negative_cash: true, accounts: [{cash_account_id, balance_after}]} = the accounts that were shown and the figure under
--      each. It covers an account only when what is left is not lower than what was shown: another payment in between asks again. The repeat of a
--      call that was posted already (its request id) answers `replayed` and is not judged again.
--   E. The figures are for a member who may see that balance: the rule of report_cash_movement (reports.profit.view, the box's branch, and
--      inventory.cost.view when the box has lines of an entry that says a cost). Anyone else is told that it goes below zero, without them, and
--      his confirmation needs none.
--   F. A confirmed one leaves an audit row per account: action `negative_cash_confirmed` on the journal entry, so that who may not read a payroll
--      or a cost entry does not read its amount here either (audit_log_list). A payment that is not confirmed leaves nothing.
--      ACCEPTED: the row keeps its balances, they are its purpose. A member with audit.view reads them there even when E hides them from him; it
--      takes an owner who took inventory.cost.view away from him: every default role with audit.view has it.
--   G. WARN AND ALLOW IS NOT A CONTROL. The functions inside can still be called by themselves, and then nothing is asked: so does the app in
--      production until the new one is out, and one rolled back; neither is ever refused by this file.
--   H. Locks: an advisory lock per account, taken last, in the order of its key, by nothing but this function: who holds one waits for nothing
--      more, so it adds no deadlock, with another payer or with a till's upload.
--   I. NOT here. The till: pos_sync, pos_shift_close, sync_issue_resolve post what already happened at a drawer, offline. Money in:
--      customer_receipt_post, purchase_return_post, purchase_invoice_cancel. No screen to ask on: sales_invoice_cancel of a posted invoice (the
--      app cancels drafts only). Corrections of opening figures, not payments: opening_balances_apply and _undo.
-- New: public.cash_checked_post. No table, policy, permission, error code or existing function changes.
set local lock_timeout = '5s';

create function public.cash_checked_post(p_company_id uuid, p_action text, p_args jsonb, p_options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzccp$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  -- {key: type}, `?` = may be left out
  v_keys jsonb := case p_action
    when 'voucher_post'          then '{"voucher_id":"uuid"}'
    when 'voucher_cancel'        then '{"voucher_id":"uuid","reason":"text"}'
    when 'supplier_payment_post' then '{"payment":"object"}'
    when 'advance_create'        then '{"advance":"object"}'
    when 'payroll_run_pay'       then '{"run_id":"uuid","cash_account_id":"uuid","employee_ids":"uuids?"}'
    when 'purchase_invoice_post' then '{"invoice_id":"uuid","request_id":"uuid"}'
    when 'sales_invoice_post'    then '{"invoice_id":"uuid","approval":"object?"}'
    when 'sales_return_post'     then '{"return":"object","approval":"object?"}'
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
      v_res := public.voucher_post(p_company_id, (p_args ->> 'voucher_id')::uuid);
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
revoke execute on function public.cash_checked_post(uuid, text, jsonb, jsonb) from public, anon;
grant execute on function public.cash_checked_post(uuid, text, jsonb, jsonb) to authenticated;
