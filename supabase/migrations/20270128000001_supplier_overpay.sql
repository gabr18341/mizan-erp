-- T014-3: paying a supplier more than he is owed needs an explicit yes, asked for by the database.
-- Before: 9,000 paid on a debt of 1,000 was posted without a word, and 8,000 stayed on his account.
-- Decisions (owner, 26 Dec 2026):
--  A. Owed = the lesser of two sums of the supplier's open items now (private.supplier_open_items, the rule of the payables aging and of the payment form:
--     open invoices and opening balances, less returns, credit notes and earlier advances):
--       in the payer's branches, each invoice at most what no payment has taken yet; and
--       in the whole company, so that what another branch's box has paid (an opening, an advance, part of a returned invoice) is not paid twice by a payer
--       who does not see that payment. Such a payer may learn from the refusal that the company owes less than his branches show; that is its purpose.
--     Every date counts: a payment dated back is judged by today's debt. surplus = amount + earned discount - owed.
--     Pounds paid to a dollar supplier settle only the documents they name: owed = the value of the named dollars at the payment's rate, and of no more
--     dollars than he is owed in net. An invoice can be open while nothing is owed (a return or an advance against it), so naming it is not enough.
--  B. A surplus is refused with VALIDATION_FAILED {field: 'amount', code: 'exceeds_owed', currency, owed, surplus} unless the call carries `confirm_surplus`, the
--     surplus he was shown. The yes covers up to its figure: a larger one than the surplus is accepted, a surplus grown past it (a colleague paid meanwhile) is
--     asked about again. `allocations: []` (an advance on his account) is itself the yes. supplier_payment_post still wants pounds paid to a dollar supplier to
--     equal the invoices they take (not_fully_allocated), and confirm_surplus does not open that; when they do equal, the rule here is judged as well.
--  C. One check for both ways, in private.voucher_post_core. supplier_payment_post takes the key in p_payment, outside the hash of its request (a lost answer sent
--     again without it is the same payment); voucher_post has no JSON of its own, so its yes travels in the args of cash_checked_post, and a direct
--     voucher_post above what is owed is always refused. The yes reaches the core in a setting of the transaction, as mizan.named_debit_voucher does.
--  D. A caller of voucher_post without purchases.payment.post or inventory.cost.view may not learn the debt: every payment of his to a supplier is refused with
--     {field: 'amount', code: 'surplus_unconfirmed'}, no figure, until a yes comes with it, whatever is owed.
--  E. The money, the accounts and the place of the surplus (his account) do not change. The voucher's `post` audit row says only that
--     a yes came with the payment ({surplus_confirmed: true}); it depends on what was sent, never on the debt, and holds no figure: the row is read with
--     audit.view alone. Who may read the supplier's account finds the figure in the voucher, as what it left unallocated.
-- Redefined, same signature, security and grants; what is added stands between the marks T14-3 (scripts/__tests__/t14-overpay-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ private.voucher_post_core (latest earlier body: 20270120000008_hr_payroll.sql)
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

-- ================================================================ public.supplier_payment_post (latest earlier body: 20270120000006_pur_payments_reports.sql)
create or replace function public.supplier_payment_post(p_company_id uuid, p_payment jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzspay$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_hash text;
  v_prev public.vouchers%rowtype;
  v_replay boolean := false;
  v_sup public.suppliers%rowtype;
  v_sup_id uuid;
  v_box public.cash_accounts%rowtype;
  v_box_id uuid;
  v_amount numeric;
  v_disc numeric := 0;
  v_total numeric;
  v_date date;
  v_today date;
  v_ref text;
  v_notes text;
  v_att text;
  v_auto boolean := true;
  v_list jsonb := '[]'::jsonb;
  v_a jsonb;
  v_i int := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_doc uuid;
  v_amt numeric;
  v_at timestamptz;
  v_rate numeric;
  v_left numeric;
  v_susd numeric := 0;
  v_ssdg numeric := 0;
  v_take numeric;
  v_icur text;
  v_idate date;
  v_istatus text;
  v_cdate date;
  v_owed numeric;
  v_taken numeric;
  r record;
  v_id uuid;
  v_post jsonb;
  v_scope uuid[];
  v_res jsonb;
begin
  perform private.authorize(p_company_id, 'purchases.payment.post');
  -- final fix wave 2: cost view first, company-level, so no payload (a missing or garbled box included) reaches the allocation refusals
  -- that name purchase documents and their open amounts; the box's / stored payment's branch is judged again below (A1)
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_payment is null or jsonb_typeof(p_payment) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'payment', 'code', 'invalid')))::text;
  end if;

  -- the request id first: a repeat is answered before anything is judged again (Review Focus 2)
  if coalesce(jsonb_typeof(p_payment -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_payment -> 'request_id') <> 'string' or (p_payment ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_payment ->> 'request_id')::uuid;
  v_hash := md5((p_payment - 'request_id'/*T14-3>*/ - 'confirm_surplus'/*<T14-3*/)::text);
  perform pg_advisory_xact_lock(hashtextextended('supplier_payment_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_prev from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'purchases.payment.post', v_prev.branch_id);
    -- final fix wave A1: the stored result names purchase invoices and their amounts (q8: cost), as the voucher path requires
    perform private.authorize(p_company_id, 'inventory.cost.view', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash is distinct from v_hash or v_prev.status <> 'posted' or v_prev.type <> 'payment'
       or v_prev.party_type is distinct from 'supplier' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_id := v_prev.id;
  else
    -- the box (scope is judged the moment it is found)
    if coalesce(jsonb_typeof(p_payment -> 'cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'cash_account_id') <> 'string' or (p_payment ->> 'cash_account_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    else
      v_box_id := (p_payment ->> 'cash_account_id')::uuid;
      select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = v_box_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
        v_box_id := null;
      else
        perform private.authorize(p_company_id, 'purchases.payment.post', v_box.branch_id);
        -- final fix wave A1: open purchase invoices (numbers, amounts, exceeds_open {open}) are cost (q8); the generic voucher path
        -- (voucher_save_draft / voucher_post) already requires inventory.cost.view at the box's branch
        perform private.authorize(p_company_id, 'inventory.cost.view', v_box.branch_id);
        if not v_box.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        end if;
      end if;
    end if;

    -- the supplier: company-wide (no branch restriction); an inactive supplier may still be paid (20270120000002 C). Locked FOR NO KEY UPDATE:
    -- the payments of one supplier queue, and supplier_opening_undo takes the same lock
    if coalesce(jsonb_typeof(p_payment -> 'supplier_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'supplier_id') <> 'string' or (p_payment ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup_id := (p_payment ->> 'supplier_id')::uuid;
      select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_sup_id for no key update;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'not_found');
        v_sup_id := null;
      end if;
    end if;

    -- currency: the box's; the box must be in the supplier's currency or SDG (an SDG box pays dollar invoices at the rate of the payment date)
    if coalesce(jsonb_typeof(p_payment -> 'currency'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'currency') <> 'string' or (p_payment ->> 'currency') not in ('SDG', 'USD') then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
      elsif v_box_id is not null and (p_payment ->> 'currency') <> v_box.currency then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'mismatch');
      end if;
    end if;
    if v_box_id is not null and v_sup_id is not null and v_box.currency <> v_sup.currency and v_box.currency <> 'SDG' then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'currency_mismatch');
    end if;

    -- amount and the earned discount: to the cent in SDG and USD (the receipts' rule)
    if coalesce(jsonb_typeof(p_payment -> 'amount'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
    elsif jsonb_typeof(p_payment -> 'amount') <> 'number' then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := (p_payment ->> 'amount')::numeric;
      if v_amount <= 0 or v_amount >= 1000000000000 or v_amount <> round(v_amount, 2) then
        v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
        v_amount := null;
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'discount_earned'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'discount_earned') <> 'number'
         or (p_payment ->> 'discount_earned')::numeric < 0 or (p_payment ->> 'discount_earned')::numeric >= 1000000000000
         or (p_payment ->> 'discount_earned')::numeric <> round((p_payment ->> 'discount_earned')::numeric, 2) then
        v_errors := v_errors || jsonb_build_object('field', 'discount_earned', 'code', 'invalid');
      else
        v_disc := (p_payment ->> 'discount_earned')::numeric;
        if v_disc > 0 and not exists (select 1 from public.accounts a where a.company_id = p_company_id and a.code = '4214'
                                                                         and not a.is_group and a.is_active) then
          v_errors := v_errors || jsonb_build_object('field', 'discount_earned', 'code', 'account_missing', 'account_code', '4214');
        end if;
      end if;
    end if;

/*T14-3>*/    -- his yes to a surplus: the figure he was shown
    if coalesce(jsonb_typeof(p_payment -> 'confirm_surplus'), 'null') <> 'null'
       and (jsonb_typeof(p_payment -> 'confirm_surplus') <> 'number' or (p_payment ->> 'confirm_surplus')::numeric < 0
            or (p_payment ->> 'confirm_surplus')::numeric <> round((p_payment ->> 'confirm_surplus')::numeric, 2)) then
      v_errors := v_errors || jsonb_build_object('field', 'confirm_surplus', 'code', 'invalid');
    end if;/*<T14-3*/
    -- date
    select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
    v_date := v_today;
    if coalesce(jsonb_typeof(p_payment -> 'payment_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_payment -> 'payment_date') <> 'string' or (p_payment ->> 'payment_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
          raise exception 'x';
        end if;
        v_date := (p_payment ->> 'payment_date')::date;
        if v_date > v_today then
          v_errors := v_errors || jsonb_build_object('field', 'payment_date', 'code', 'future');
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'payment_date', 'code', 'invalid');
        v_date := v_today;
      end;
    end if;

    -- texts (the voucher rules); the attachment is the receipt image (Bankak) in the existing bucket, '<company_id>/...'
    if coalesce(jsonb_typeof(p_payment -> 'reference'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'reference') = 'string' and char_length(btrim(p_payment ->> 'reference')) <= 120 then
        v_ref := nullif(btrim(p_payment ->> 'reference'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'notes'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'notes') = 'string' and char_length(btrim(p_payment ->> 'notes')) <= 500 then
        v_notes := nullif(btrim(p_payment ->> 'notes'), '');
      else
        v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
      end if;
    end if;
    if coalesce(jsonb_typeof(p_payment -> 'attachment_path'), 'null') <> 'null' then
      if jsonb_typeof(p_payment -> 'attachment_path') = 'string'
         and char_length(p_payment ->> 'attachment_path') <= 500
         and (p_payment ->> 'attachment_path') like (p_company_id::text || '/_%')
         and (p_payment ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
        v_att := p_payment ->> 'attachment_path';
      else
        v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
      end if;
    end if;

    -- explicit allocations [{document_type, document_id, amount}] (amount in the document currency, at most 2 decimals)
    if coalesce(jsonb_typeof(p_payment -> 'allocations'), 'null') <> 'null' then
      v_auto := false;
      if jsonb_typeof(p_payment -> 'allocations') <> 'array' or jsonb_array_length(p_payment -> 'allocations') > 500 then
        v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
      else
        for v_a in select e from jsonb_array_elements(p_payment -> 'allocations') e loop
          v_i := v_i + 1;
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'amount') is distinct from 'number'
             or jsonb_typeof(v_a -> 'document_type') is distinct from 'string' or jsonb_typeof(v_a -> 'document_id') is distinct from 'string'
             or (v_a ->> 'document_id') !~ c_uuid then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
            continue;
          end if;
          v_dtype := v_a ->> 'document_type';
          v_doc := (v_a ->> 'document_id')::uuid;
          v_amt := (v_a ->> 'amount')::numeric;
          if v_amt <= 0 or v_amt <> round(v_amt, 2) or v_amt >= 1000000000000 then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'invalid');
          elsif (v_dtype || ':' || v_doc::text) = any (v_seen) then
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'duplicate');
          elsif v_dtype = 'purchase_return' then
            -- the direction rule (A): a return is what the supplier owes us; a payment never names it (a supplier receipt does)
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'wrong_direction');
          elsif v_dtype = 'purchase_invoice' then
            select i.currency, i.invoice_date, i.status into v_icur, v_idate, v_istatus from public.purchase_invoices i
             where i.company_id = p_company_id and i.id = v_doc and i.supplier_id is not distinct from v_sup_id
               and private.can_access_branch(p_company_id, i.branch_id);
            if not found then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
            elsif v_istatus <> 'posted' then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_open', 'document_id', v_doc);
            elsif v_idate > v_date then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_invoice', 'invoice_date', v_idate);
            elsif v_box_id is not null and v_sup_id is not null
                  and not (v_icur = v_box.currency or (v_icur = 'USD' and v_box.currency = 'SDG' and v_sup.currency = 'USD')) then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
            else
              v_list := v_list || jsonb_build_object('document_type', 'purchase_invoice', 'document_id', v_doc, 'amount', v_amt);
              if v_icur = 'USD' then v_susd := v_susd + v_amt; else v_ssdg := v_ssdg + v_amt; end if;
            end if;
          elsif v_dtype = 'supplier_credit' then
            -- a live credit line of THIS supplier (an opening line, ...) on a branch the caller covers, in his currency
            select l.entry_date into v_cdate
              from public.journal_lines l
              join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
             where l.company_id = p_company_id and l.id = v_doc and l.party_type = 'supplier' and l.party_id = v_sup_id and l.credit > 0
               and e.status = 'posted' and e.source_type not in ('reversal', 'purchase_invoice')
               and (v_sup.currency = 'SDG' or l.currency = 'USD')
               and private.can_access_branch(p_company_id, l.branch_id);
            if not found then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'not_found');
            elsif v_cdate > v_date then
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'before_credit', 'credit_date', v_cdate);
            elsif v_box_id is not null and v_box.currency <> v_sup.currency then
              -- the S29 mirror: an SDG payment to a USD supplier settles USD invoices only; a USD opening is paid from a USD box
              v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'currency_mismatch');
            else
              -- at most what the line still owes (after the payments naming it and the debits on account oldest first, company-wide)
              select o.owed into v_owed from private.supplier_open_items(p_company_id, v_sup_id) o where o.kind = 'credit' and o.doc_id = v_doc;
              if v_amt > coalesce(v_owed, 0) then
                v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'exceeds_open', 'document_id', v_doc,
                                                           'open', coalesce(v_owed, 0));
              else
                v_list := v_list || jsonb_build_object('document_type', 'supplier_credit', 'document_id', v_doc, 'amount', v_amt);
                v_ssdg := v_ssdg + case when v_sup.currency = 'SDG' then v_amt else 0 end;
                v_susd := v_susd + case when v_sup.currency = 'USD' then v_amt else 0 end;
              end if;
            end if;
          else
            v_errors := v_errors || jsonb_build_object('field', 'allocations', 'line', v_i, 'code', 'unknown_document_type');
          end if;
          v_seen := v_seen || (v_dtype || ':' || v_doc::text);
        end loop;
      end if;
    end if;

    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- one instant: the rate in force on the PAYMENT date (private.sales_rate_at, the receipts' rule) for the plan and the posting alike
    v_at := private.sales_rate_at(p_company_id, v_date);
    if v_box.currency = 'SDG' and v_sup.currency = 'USD' then
      v_rate := private.current_rate(p_company_id, 'USD', v_at);
    end if;
    v_total := v_amount + v_disc;   -- what settles: the money and the earned discount (C)

    -- the automatic plan (D): the OLDEST DEBT first, openings included (the O39 mirror), over the caller's branches, dated on or before the
    -- payment: the supplier's items still owed in private.supplier_open_items (an invoice: what it still owes after the debits on account,
    -- so a purchase return or an earlier advance nets against it; never above what is not yet allocated to it), ordered by due date (nulls
    -- last), date, a credit line before an invoice of the same day, posting time, number, id. A credit line's part stays on account.
    if v_auto then
      v_left := v_total;
      select array_agg(b.id) into v_scope from public.branches b
       where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id);
      for r in
        select x.kind, x.id, x.open from (
          select o.kind, o.doc_id as id,
                 case when o.kind = 'invoice'
                      then least(o.owed, i.balance_due - private.document_allocated(p_company_id, 'purchase_invoice', i.id)) else o.owed end as open,
                 o.due_date as due, o.doc_date as dt, case when o.kind = 'invoice' then 1 else 0 end as k, i.posted_at as pa, i.number as num
            from private.supplier_open_items(p_company_id, v_sup.id, v_scope) o
            left join public.purchase_invoices i on o.kind = 'invoice' and i.company_id = p_company_id and i.id = o.doc_id
           where o.kind in ('invoice', 'credit') and o.owed > 0 and o.doc_date <= v_date
             and not (o.kind = 'credit' and v_box.currency = 'SDG' and v_sup.currency = 'USD')) x
         order by x.due nulls last, x.dt, x.k, x.pa, x.num collate "C", x.id
      loop
        exit when v_left <= 0;
        continue when r.open <= 0;
        if r.kind = 'credit' then
          v_take := least(r.open, v_left);     -- on account, applied to this line by the open-items rule
          v_left := v_left - v_take;
          continue;
        end if;
        if v_sup.currency = 'USD' and v_box.currency = 'SDG' then
          -- the largest take whose round_money(dollars x rate) the payment covers (the receipts' rule, + 0.005 for a retry with 'expected')
          v_take := least(r.open, trunc((v_total + 0.005) / v_rate, 4) - v_susd);
          while v_take > 0 and private.round_money((v_susd + v_take) * v_rate) > v_total loop
            v_take := v_take - 0.0001;
          end loop;
          exit when v_take <= 0;
          v_susd := v_susd + v_take;
          v_left := v_total - private.round_money(v_susd * v_rate);
        else
          v_take := least(r.open, v_left);
          v_left := v_left - v_take;
          if v_sup.currency = 'USD' then v_susd := v_susd + v_take; else v_ssdg := v_ssdg + v_take; end if;
        end if;
        v_list := v_list || jsonb_build_object('document_type', 'purchase_invoice', 'document_id', r.id, 'amount', v_take);
      end loop;
    end if;

    -- the S29 mirror: an SDG payment to a USD supplier settles USD INVOICES only and in full (no SDG party line on a USD supplier)
    if v_box.currency = 'SDG' and v_sup.currency = 'USD' and v_total is distinct from private.round_money(v_susd * v_rate) then
      if v_auto and v_susd = 0 and exists (select 1 from private.supplier_open_items(p_company_id, v_sup.id) o where o.kind = 'credit' and o.owed > 0) then
        v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'usd_required_for_opening_balance');
      elsif private.round_money(v_susd * v_rate) > v_total then
        v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'exceeds_amount',
                                                   'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
      else
        v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'not_fully_allocated',
                                                   'expected', private.round_money(v_susd * v_rate), 'rule', 'invoices_only');
      end if;
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- C: an earned discount settles debts: what the allocations take (in the box currency) must cover it, else it would sit on account
    if v_disc > 0 then
      v_taken := case when v_box.currency = 'USD' then v_susd
                      else v_ssdg + coalesce(private.round_money(v_susd * coalesce(v_rate, private.current_rate(p_company_id, 'USD', v_at))), 0) end;
      if v_taken < v_disc then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'discount_earned', 'code', 'exceeds_allocated', 'allocated', v_taken)))::text;
      end if;
    end if;

    v_id := gen_random_uuid();
    -- only this RPC may carry 'supplier_credit' allocations (private.voucher_named_debit_guard, the customer_receipt_post mark)
    perform set_config('mizan.named_debit_voucher', v_id::text, true);
    insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, party_type, party_id, currency, exchange_rate,
                                 amount, discount_amount, reference, notes, attachment_path, draft_allocations, created_by, client_request_id, request_hash)
    values (v_id, p_company_id, v_box.branch_id, 'payment', 'draft', v_date, v_box.id, 'supplier', v_sup.id, v_box.currency,
            case when v_box.currency = 'SDG' then 1 end, v_amount, v_disc, v_ref, v_notes, v_att,
            case when jsonb_array_length(v_list) > 0 then v_list end, v_uid, v_req, v_hash);
    perform 1 from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
/*T14-3>*/    -- allocations [] («an advance on his account») is a yes to all of it
    perform set_config('mizan.supplier_surplus', case when p_payment -> 'allocations' = '[]'::jsonb then 'advance' else coalesce(p_payment ->> 'confirm_surplus', '') end, true);/*<T14-3*/
    v_post := private.voucher_post_core(p_company_id, v_id, v_at, clock_timestamp());
/*T14-3>*/    perform set_config('mizan.supplier_surplus', '', true);/*<T14-3*/
    perform set_config('mizan.named_debit_voucher', '', true);
  end if;

  -- the result, from the stored rows (a replay returns the same figures)
  select jsonb_build_object(
    'id', v.id, 'number', v.number, 'status', v.status, 'supplier_id', v.party_id, 'payment_date', v.voucher_date,
    'cash_account_id', v.cash_account_id, 'currency', v.currency, 'amount', v.amount, 'discount_earned', v.discount_amount,
    'exchange_rate', v.exchange_rate, 'amount_base', v.amount_base, 'journal_entry_id', v.journal_entry_id,
    'reference', v.reference, 'attachment_path', v.attachment_path,
    'allocations', coalesce(al.list, '[]'::jsonb),
    'unallocated', v.amount + v.discount_amount
                   - case when v.currency = 'USD' then al.usd else al.sdg + coalesce(private.round_money(al.usd * al.rate_usd), 0) end,
    'fx_diff_base', al.fx)
    into v_res
    from public.vouchers v
    cross join lateral (
      select jsonb_agg(jsonb_build_object('document_type', a.document_type, 'document_id', a.document_id, 'number', i.number,
                                          'supplier_invoice_no', i.supplier_invoice_no, 'doc_date', coalesce(i.invoice_date, l.entry_date),
                                          'currency', a.currency, 'amount', a.amount, 'rate_doc', a.rate_doc, 'rate_pay', a.rate_pay,
                                          'fx_diff_base', a.fx_diff_base)
                       order by coalesce(i.invoice_date, l.entry_date), i.posted_at nulls first, i.number collate "C", a.document_id) as list,
             coalesce(sum(a.amount) filter (where a.currency = 'SDG'), 0) as sdg,
             coalesce(sum(a.amount) filter (where a.currency = 'USD'), 0) as usd,
             max(a.rate_pay) filter (where a.currency = 'USD') as rate_usd,
             coalesce(sum(a.fx_diff_base), 0) as fx
        from public.voucher_allocations a
        left join public.purchase_invoices i on a.document_type = 'purchase_invoice' and i.company_id = a.company_id and i.id = a.document_id
        left join public.journal_lines l on a.document_type = 'supplier_credit' and l.company_id = a.company_id and l.id = a.document_id
       where a.company_id = v.company_id and a.voucher_id = v.id) al
   where v.company_id = p_company_id and v.id = v_id;

  if v_replay then
    return v_res || jsonb_build_object('warnings', '[]'::jsonb, 'replayed', true);
  end if;
  perform private.audit_event(p_company_id, 'supplier_payment_post', 'vouchers', v_id, v_res ->> 'number',
    jsonb_build_object('supplier_id', v_sup.id, 'amount', v_amount, 'discount_earned', v_disc, 'currency', v_box.currency,
                       'allocations', jsonb_array_length(v_res -> 'allocations'), 'auto', v_auto));
  return v_res || jsonb_build_object('warnings', coalesce(v_post -> 'warnings', '[]'::jsonb));
end $mzspay$;

-- ================================================================ public.cash_checked_post (latest earlier body: 20270122000009_cash_checked_post.sql)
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
