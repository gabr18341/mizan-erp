-- T013 PR 4b, file 3: an expense of an import paid from a box. The posting of a voucher takes the rate that import_expense_post says for that one call, and the question of a box below
-- zero is asked of it too. For every other voucher nothing changes: the setting is empty. What this PR adds stands between /*T13-4b>*/ and /*<T13-4b*/ in this file and the next five.
set local lock_timeout = '5s';

-- ================================================================ private.voucher_post_core (latest earlier body: 20270128000001_supplier_overpay.sql)
create or replace function private.voucher_post_core(p_company_id uuid, p_voucher_id uuid, p_at timestamptz, p_posted_at timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.vouchers%rowtype;
  v_perm text;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_to_branch uuid;
  v_at timestamptz;
  v_rate numeric;
  v_base numeric;
  v_d numeric := 0;
  v_cat_type text;
  v_acc public.accounts%rowtype;
  v_key text;
  v_all jsonb;
  v_final jsonb;
  v_party jsonb;
  v_plines jsonb;
  v_pside text;
  v_susd numeric := 0;
  v_rpay numeric;
  v_usd_base numeric;
  v_cashline jsonb;
  v_desc text;
  v_entry uuid;
  v_number text;
  v_warnings jsonb := '[]'::jsonb;
  v_age int;
  v_disc_acc uuid;   -- T5-6 (C): 4214 «خصم مكتسب»
  v_payroll boolean;  -- T5-8 (G)
/*T14-3>*/  v_sup public.suppliers%rowtype;
  v_yes text;             -- the surplus he said yes to, a larger one than there is included; 'advance' = all of it; empty = nothing was said
  v_paid numeric; v_owed numeric; v_surplus numeric := 0;/*<T14-3*/
begin
  -- the caller holds the voucher row FOR UPDATE and has judged permission, scope and status
  select * into v from public.vouchers x where x.company_id = p_company_id and x.id = p_voucher_id;

  -- state may have changed since the draft was saved
  select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v.cash_account_id;
  if not v_cash.is_active then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'cash_account_id', 'code', 'inactive')))::text;
  end if;
  if v.to_cash_account_id is not null then
    select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v.to_cash_account_id;
    if not v_to.is_active then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive')))::text;
    end if;
  end if;
  -- T5-8 (G): a payroll pay voucher (payroll_run_pay) debits 2121 (salaries_payable, a system account) per payroll line branch
  v_payroll := exists (select 1 from public.payroll_payments p where p.company_id = p_company_id and p.voucher_id = v.id);
  if v.counter_account_id is not null and v.type <> 'expense' and not v_payroll then   -- T5-8: not for a payroll pay voucher
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    if not found or v_acc.is_group or not v_acc.is_active or v_acc.system_key is not null or v_acc.is_control   -- CA
       or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id) then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;
  if v.type = 'expense' then
    select a.* into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v.counter_account_id;
    v_cat_type := v_acc.type;
    if v_cat_type is distinct from 'expense' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_expense')))::text;
    end if;
    if v_acc.system_key is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'category_account_id', 'code', 'not_allowed')))::text;
    end if;
  end if;

/*T14-3>*/  -- one supplier's payments queue here, so each one sees what the last one paid; before the invoices are locked (purchase_invoice_cancel's order)
  if v.type = 'payment' and v.party_type = 'supplier' then
    select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v.party_id for no key update;
  end if;/*<T14-3*/
  -- one instant, one rate
  v_at := p_at;
  v_rate := private.current_rate(p_company_id, v.currency, v_at);
/*T13-4b>*/  v_rate := coalesce(nullif(current_setting('mizan.voucher_rate', true), '')::numeric, v_rate);      -- the rate typed on an expense of an import: import_expense_post alone sets it
/*<T13-4b*/
  v_base := private.round_money(v.amount * v_rate);
  update public.vouchers x set exchange_rate = v_rate, amount_base = v_base, updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  if v.draft_allocations is not null and jsonb_array_length(v.draft_allocations) > 0 then
    v_d := private.allocate_settlement(p_company_id, v.id, v.draft_allocations, v_at);
    select coalesce(sum(al.amount) filter (where al.currency = 'USD'), 0), max(al.rate_pay) filter (where al.currency = 'USD')
      into v_susd, v_rpay
      from public.voucher_allocations al where al.company_id = p_company_id and al.voucher_id = v.id;
  end if;

/*T14-3>*/  -- a payment to a supplier above what he is owed waits for a yes (the header, A to D)
  if v_sup.id is not null then
    v_paid := v.amount + v.discount_amount;
    -- the lesser of what is open to him in his branches and what the whole company owes the supplier: a payment, a return or an advance of a branch
    -- he does not see has already settled his part of it
    select least(
             (select coalesce(sum(case when o.kind = 'invoice' then greatest(least(o.owed, i.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', i.id)), 0)
                                       else o.owed end), 0)
                from private.supplier_open_items(p_company_id, v_sup.id, array(select b.id from public.branches b where b.company_id = p_company_id
                                                                                                                   and private.can_access_branch(p_company_id, b.id))) o
                left join public.purchase_invoices i on o.kind = 'invoice' and i.company_id = p_company_id and i.id = o.doc_id
               where o.kind in ('invoice', 'credit')),
             (select coalesce(sum(o.owed), 0) from private.supplier_open_items(p_company_id, v_sup.id) o where o.kind in ('invoice', 'credit')))
      into v_owed;
    if v.currency = 'SDG' and v_sup.currency = 'USD' then
      -- pounds settle only the documents they name, and of the dollar ones no more than the net dollars owed
      select coalesce(private.round_money(least(v_susd, v_owed) * v_rpay), 0) + coalesce(sum(al.amount), 0) into v_owed
        from public.voucher_allocations al where al.company_id = p_company_id and al.voucher_id = v.id and al.currency = 'SDG';
    elsif v.currency <> v_sup.currency then
      v_paid := private.round_money(v_paid * v_rate);                  -- dollars paid to a pound supplier
    end if;
    v_surplus := greatest(v_paid - v_owed, 0);
    v_yes := coalesce(current_setting('mizan.supplier_surplus', true), '');
    if v_yes <> 'advance' then
      if not (private.has_permission(p_company_id, 'purchases.payment.post') and private.has_permission(p_company_id, 'inventory.cost.view')) then
        -- D: he may not know the debt, so he is asked whatever it is: an amount tried tells him nothing
        if v_yes = '' then
          raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
            detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'amount', 'code', 'surplus_unconfirmed')))::text;
        end if;
      -- a yes covers any surplus up to its figure; a surplus that has grown past it is asked about again
      elsif v_surplus > coalesce(nullif(v_yes, '')::numeric, 0) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'amount', 'code', 'exceeds_owed', 'currency', case v.currency when 'SDG' then 'SDG' else v_sup.currency end,
                                                                                     'owed', v_owed, 'surplus', v_surplus)))::text;
      end if;
    end if;
  end if;
/*<T14-3*/
  -- Lines in construction order; debits are then listed first, each side in construction order.
  -- The box line is in the box currency. A party line carries the party; with USD documents it is in USD at the voucher's
  -- USD rate (so the party account's amount_currency clears), an SDG adjustment line on the SAME party account brings its
  -- base to the documents' value (D = the sum of the differences: opposite side of the party line when D > 0, the same
  -- side when D < 0) and D goes to fx_gain / fx_loss (a receipt gains when D > 0, a payment loses).
  v_cashline := jsonb_build_object('account_id', v_cash.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                                   'branch_id', v.branch_id, case when v.type = 'receipt' then 'debit' else 'credit' end, v.amount);
  if v.type = 'transfer' then
    v_all := jsonb_build_array(
      jsonb_build_object('account_id', v_to.account_id, 'currency', v.currency, 'exchange_rate', v_rate,
                         'branch_id', v_to.branch_id, 'debit', v.amount),
      v_cashline);
  else
    v_pside := case when v.type = 'receipt' then 'credit' else 'debit' end;
    if v.party_id is not null then
      v_key := case v.party_type when 'customer' then 'ar' when 'supplier' then 'ap' else 'employee_advances' end;
      v_party := jsonb_build_object('account_key', v_key, 'branch_id', v.branch_id,
                                    'party_type', v.party_type, 'party_id', v.party_id);
      if v.currency = 'USD' then
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rate, v_pside, v.amount + v.discount_amount));   -- T5-6 (C)
      elsif v_susd > 0 then
        v_usd_base := private.round_money(v_susd * v_rpay);
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'USD', 'exchange_rate', v_rpay, v_pside, v_susd));
        if v.amount + v.discount_amount - v_usd_base > 0 then   -- T5-6 (C)
          v_plines := v_plines || jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                                                                   v_pside, v.amount + v.discount_amount - v_usd_base));
        end if;
      else
        v_plines := jsonb_build_array(v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, v_pside, v.amount + v.discount_amount));   -- T5-6 (C)
      end if;
    elsif v_payroll then
      -- T5-8 (G): Dr salaries_payable on the branch of each paid line (a box of another branch: the engine adds the 1155 lines)
      select jsonb_agg(jsonb_build_object('account_key', 'salaries_payable', 'currency', 'SDG', 'exchange_rate', 1, 'branch_id', x.branch_id,
                                          v_pside, x.amt) order by x.branch_id)
        into v_plines
        from (select pl.branch_id, sum(pl.amount) as amt
                from public.payroll_payment_lines pl join public.payroll_payments p on p.company_id = pl.company_id and p.id = pl.payment_id
               where p.company_id = p_company_id and p.voucher_id = v.id group by 1 having sum(pl.amount) <> 0) x;
    else
      v_plines := jsonb_build_array(jsonb_build_object('account_id', v.counter_account_id, 'currency', v.currency,
                                    'exchange_rate', v_rate, 'branch_id', v.branch_id, v_pside, v.amount));
    end if;
    if v.type = 'receipt' then
      v_all := jsonb_build_array(v_cashline) || v_plines;
    else
      v_all := v_plines || jsonb_build_array(v_cashline);
    end if;
    -- T5-6 (C): an earned discount (a supplier payment only): the party line above took amount + discount, the discount is credited to the
    -- company's account 4214 «خصم مكتسب» (an active leaf account; found by its code, as 5112 is) in the box currency at the voucher's rate
    if v.discount_amount > 0 then
      select a.id into v_disc_acc from public.accounts a
       where a.company_id = p_company_id and a.code = '4214' and not a.is_group and a.is_active;
      if v_disc_acc is null then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'discount_earned', 'code', 'account_missing', 'account_code', '4214')))::text;
      end if;
      v_all := v_all || jsonb_build_array(jsonb_build_object('account_id', v_disc_acc, 'currency', v.currency, 'exchange_rate', v_rate,
                                                             'branch_id', v.branch_id, 'credit', v.discount_amount));
    end if;
    if v_d <> 0 then
      v_all := v_all || jsonb_build_array(
        v_party || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1,
                                      case when v_d > 0 then (case when v_pside = 'credit' then 'debit' else 'credit' end) else v_pside end,
                                      abs(v_d)),
        jsonb_build_object('account_key', case when (v.type = 'receipt') = (v_d > 0) then 'fx_gain' else 'fx_loss' end,
                           'branch_id', v.branch_id, 'currency', 'SDG', 'exchange_rate', 1,
                           case when (v.type = 'receipt') = (v_d > 0) then 'credit' else 'debit' end, abs(v_d)));
    end if;
  end if;
  select coalesce(jsonb_agg(e order by n) filter (where e ? 'debit'), '[]'::jsonb)
         || coalesce(jsonb_agg(e order by n) filter (where e ? 'credit'), '[]'::jsonb)
    into v_final from jsonb_array_elements(v_all) with ordinality as t(e, n);

  v_desc := left(case v.type when 'receipt' then 'سند قبض' when 'payment' then 'سند صرف'
                              when 'expense' then 'مصروف' else 'تحويل بين الصناديق' end
                 || coalesce(' - ' || v.notes, ''), 500);
  v_entry := private.post_journal(p_company_id, v.branch_id, v.voucher_date, 'voucher', v.id, v_desc, v_final);

  v_number := private.next_number(p_company_id, v.branch_id, v.type);
  update public.vouchers x
     set status = 'posted', number = v_number, journal_entry_id = v_entry, draft_allocations = null,
         posted_at = coalesce(p_posted_at, v_at), posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
   where x.company_id = p_company_id and x.id = v.id;

  perform private.audit_event(p_company_id, 'post', 'vouchers', v.id, v_number,
    jsonb_build_object('type', v.type, 'amount', v.amount, 'currency', v.currency, 'exchange_rate', v_rate,
                       'entry_id', v_entry, 'fx_diff_base', v_d, 'discount_amount', v.discount_amount)/*T14-3>*/ || case when v_yes <> '' then jsonb_build_object('surplus_confirmed', true) else '{}'::jsonb end/*<T14-3*/);   -- T5-6 (C)

  if v.currency <> 'SDG' then
    v_age := private.rate_age_minutes(p_company_id, v.currency, v_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v.currency, 'age_minutes', v_age));
    end if;
  end if;
  return jsonb_build_object('id', v.id, 'number', v_number, 'status', 'posted', 'journal_entry_id', v_entry, 'warnings', v_warnings);
end $$;

-- ================================================================ public.cash_checked_post (latest earlier body: 20270129000001_sales_invoice_cancel_page.sql)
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
/*T13-4b>*/    when 'import_expense_post'   then '{"expense":"object"}'
/*<T13-4b*/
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
/*T13-4b>*/    when 'import_expense_post' then  -- an expense of an import
      v_res := public.import_expense_post(p_company_id, p_args -> 'expense');
      v_ekey := 'entry_id';
/*<T13-4b*/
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
