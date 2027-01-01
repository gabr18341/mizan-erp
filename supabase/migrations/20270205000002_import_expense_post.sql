-- T013 PR 4b, file 2: record an expense of an import, and cancel a supplier's bill. Paid from a box or bank it is an expense voucher, posted as every other; owed to a supplier it is
-- a bill (IEX): the account takes what is left of his line after the tax, the tax goes to its own account, he is owed the whole. The app of before calls neither: safe alone.
-- Locks: the request, the supplier, the account, the period, the sequences journal then IEX. The cancel: the request, the supplier, the bill, its entry, journal.
set local lock_timeout = '5s';

-- ================================================================ public.import_expense_post
create function public.import_expense_post(p_company_id uuid, p_expense jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  c_money constant text := '^[0-9]{1,12}(\.[0-9]{1,2}0*)?$';
  p jsonb := jsonb_strip_nulls(p_expense);           -- a key that is null is a key not sent
  y jsonb;                                           -- the payee
  v_cash boolean;                                    -- paid from a box
  v_errors jsonb := '[]'::jsonb;
  v_req uuid;
  v_hash text;
  v_b public.purchase_expenses%rowtype;
  v_v public.vouchers%rowtype;
  v_box public.cash_accounts%rowtype;
  v_sup public.suppliers%rowtype;
  v_acc public.accounts%rowtype;
  v_branch uuid;
  v_cur text;
  v_today date;
  v_date date;
  v_paper date;                                      -- the day on his own paper
  v_due date;
  v_from date;                                       -- the bill's date, from which it is due
  v_first date;
  v_amount numeric;
  v_tax numeric;
  v_at timestamptz;
  v_day numeric;                                     -- the day's rate
  v_rate numeric;
  v_total numeric;                                   -- pounds
  v_taxb numeric;
  v_ref text;
  v_desc text;
  v_age int;
  v_number text;
  v_id uuid := gen_random_uuid();
  v_entry uuid;
  v_post jsonb;
  v_warn jsonb := '[]'::jsonb;
  v_replay boolean := false;
begin
  perform private.authorize(p_company_id, 'purchases.invoice.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  -- ---------------------------------------------------------------- shape: every value is judged before it is cast
  if jsonb_typeof(p) is distinct from 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "expense", "code": "invalid"}]}';
  end if;
  y := case when jsonb_typeof(p -> 'payee') = 'object' then p -> 'payee' else '{}' end;
  v_cash := y ->> 'type' = 'cash';
  select coalesce(jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) order by q.k collate "C"), '[]'::jsonb) into v_errors from (
    select k, 'unknown' as c from jsonb_object_keys(p) k where k not in ('request_id', 'account_id', 'currency', 'amount', 'payee', 'tax_amount', 'exchange_rate', 'expense_date', 'document_date', 'due_date',
        'reference', 'description', 'attachment_path')
    union all select k, 'unknown' from jsonb_object_keys(y) k where k <> all (case y ->> 'type' when 'cash' then array['type', 'cash_account_id'] when 'supplier' then array['type', 'supplier_id', 'branch_id'] else array['type', 'cash_account_id', 'supplier_id', 'branch_id'] end)
    union all select k, 'required' from unnest(array['request_id', 'account_id', 'currency', 'amount', 'payee']) k where not p ? k
    union all select k, 'required' from unnest(case y ->> 'type' when 'cash' then array['cash_account_id'] when 'supplier' then array['supplier_id', 'branch_id'] end) k where not y ? k
    union all select 'payee', 'invalid' where p ? 'payee' and (jsonb_typeof(p -> 'payee') <> 'object' or coalesce(y ->> 'type', '') not in ('cash', 'supplier'))
    union all select k, 'invalid' from jsonb_each(p || (y - 'type')) e(k, v) where case
        when k in ('request_id', 'account_id', 'cash_account_id', 'supplier_id', 'branch_id') then jsonb_typeof(v) <> 'string' or v #>> '{}' !~* c_uuid
        when k = 'currency' then v not in ('"SDG"', '"USD"')
        when k = 'amount' then jsonb_typeof(v) not in ('number', 'string') or v #>> '{}' !~ c_money or v #>> '{}' !~ '[1-9]'
        when k = 'tax_amount' then jsonb_typeof(v) not in ('number', 'string') or v #>> '{}' !~ c_money
        when k = 'exchange_rate' then jsonb_typeof(v) not in ('number', 'string') or v #>> '{}' !~ '^[0-9]{1,12}(\.[0-9]{1,8})?$' or v #>> '{}' !~ '[1-9]'
        when k in ('expense_date', 'document_date', 'due_date') then jsonb_typeof(v) <> 'string' or v #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or not pg_input_is_valid(v #>> '{}', 'date')
        when k in ('reference', 'description') then jsonb_typeof(v) <> 'string'
        when k = 'attachment_path' then jsonb_typeof(v) <> 'string' or char_length(v #>> '{}') > 500 or v #>> '{}' not like p_company_id::text || '/_%' or v #>> '{}' ~ '(^|/)\.\.?(/|$)|//|\\' else false end
    union all select k, 'too_long' from (values ('reference', 60), ('description', 300)) m(k, n) where jsonb_typeof(p -> k) = 'string' and char_length(btrim(p ->> k)) > n) q;
  if v_errors <> '[]' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the branch: the box's own, or the one the bill names
  if v_cash then
    perform private.authorize(p_company_id, 'cash.expense.post');
    select * into v_box from public.cash_accounts c where c.company_id = p_company_id and c.id = (y ->> 'cash_account_id')::uuid;
    if not found then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "cash_account_id", "code": "not_found"}]}';
    end if;
    perform private.authorize(p_company_id, 'cash.expense.post', v_box.branch_id);
  end if;
  v_branch := coalesce(v_box.branch_id, (y ->> 'branch_id')::uuid);
  perform private.authorize(p_company_id, 'purchases.invoice.post', v_branch);

  -- ---------------------------------------------------------------- the replay of an earlier call of the same request, looked for under its lock
  v_req := (p ->> 'request_id')::uuid;
  v_hash := md5((p - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('import_expense:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_b from public.purchase_expenses b where b.company_id = p_company_id and b.client_request_id = v_req;
  select * into v_v from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
  if v_b.id is not null or v_v.id is not null then
    if coalesce(v_b.created_by, v_v.created_by) is distinct from auth.uid() then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = '{"field": "request_id"}';
    elsif coalesce(v_b.request_hash, v_v.request_hash) is distinct from v_hash or v_v.type <> 'expense' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "request_id", "code": "conflict"}]}';
    end if;
    v_replay := true;
  elsif exists (select 1 from public.purchase_expenses b where b.company_id = p_company_id and b.cancel_request_id = v_req) then       -- the id of a cancel
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "request_id", "code": "conflict"}]}';
  else
    -- -------------------------------------------------------------- the other locks, then what is refused, all of it together
    if not v_cash then
      select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = (y ->> 'supplier_id')::uuid for no key update;
    end if;
    select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = (p ->> 'account_id')::uuid for key share;      -- one who takes it out of the import accounts waits
    v_cur := p ->> 'currency';
    v_amount := (p ->> 'amount')::numeric;
    v_tax := coalesce((p ->> 'tax_amount')::numeric, 0);
    v_ref := nullif(btrim(p ->> 'reference'), '');
    v_desc := nullif(btrim(p ->> 'description'), '');
    select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    v_date := coalesce((p ->> 'expense_date')::date, v_today);
    v_paper := (p ->> 'document_date')::date;
    v_due := (p ->> 'due_date')::date;
    v_from := coalesce(v_paper, v_date);
    -- the rate: that of the day, by the rule of purchases and payments, unless another is typed by who may
    if v_cur = 'USD' then
      v_at := private.sales_rate_at(p_company_id, v_date);
      begin
        v_day := private.current_rate(p_company_id, 'USD', v_at);
      exception when raise_exception then
        v_day := null;
      end;
      v_rate := coalesce((p ->> 'exchange_rate')::numeric, v_day);
      if v_rate <> v_day or (v_day is null and v_rate is not null) then
        perform private.authorize(p_company_id, 'purchases.rate.override', v_branch);
      end if;
    else
      v_rate := 1;
    end if;
    v_total := private.round_money((v_amount + v_tax) * v_rate);
    v_taxb := private.round_money(v_tax * v_rate);
    select coalesce(jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) || q.x order by q.n), '[]'::jsonb) into v_errors from (values
      (1, 'cash_account_id', case when not v_box.is_active then 'inactive' end, '{}'::jsonb),
      (2, 'supplier_id', case when v_cash then null when v_sup.id is null then 'not_found' when not v_sup.is_active then 'inactive' end, '{}'),
      (3, 'branch_id', case when exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = v_branch and not b.is_active) then 'inactive' end, '{}'),
      (4, 'account_id', case when v_acc.import_basis is null or not v_acc.is_active then 'not_import_account' end, '{}'),
      (5, 'currency', case when v_cur <> coalesce(v_box.currency, v_sup.currency) then 'mismatch' end, '{}'),
      (6, 'amount', case when v_total - v_taxb <= 0 or v_total >= 1000000000000 or v_amount + v_tax >= 1000000000000 then 'invalid' end, '{}'),
      (7, 'tax_amount', case when v_tax = 0 then null when v_cash then 'supplier_only' when v_acc.import_customs then 'not_for_customs' when v_tax >= v_amount then 'exceeds_amount' when v_taxb = 0 then 'invalid' end, '{}'),
      (8, 'exchange_rate', case when v_cur = 'SDG' and (p ->> 'exchange_rate')::numeric <> 1 then 'not_allowed' when v_rate is null or (v_cash and v_cur = 'USD' and v_day is null) then 'missing' end, '{}'),
      (9, 'expense_date', case when v_date > v_today then 'future' end, '{}'),
      (10, 'document_date', case when v_paper is null then null when v_cash then 'supplier_only' when v_paper > v_today then 'future' when v_paper < v_date - 3650 then 'too_old' end,
        case when not v_cash and v_paper <= v_today then '{"max": 3650}' else '{}' end::jsonb),
      (11, 'due_date', case when v_due is null then null when v_cash then 'supplier_only' when v_due < v_from then 'before_bill_date' when v_due > v_from + 3650 then 'too_far' end,
        case when v_cash then '{}' when v_due < v_from then jsonb_build_object('bill_date', v_from) else '{"max": 3650}' end)) q(n, k, c, x) where q.c is not null;
    -- a closed day, last and alone: the first open one from there to today. A year that nobody has posted in yet is opened first, its own and today's
    if v_errors = '[]' then
      perform private.ensure_fiscal_year(p_company_id, v_date);
      perform private.ensure_fiscal_year(p_company_id, v_today);
      select min(greatest(f.start_date, v_date)) into v_first from public.fiscal_periods f where f.company_id = p_company_id and f.status = 'open' and f.end_date >= v_date;
      if v_first is distinct from v_date then
        v_errors := jsonb_build_array(jsonb_build_object('field', 'expense_date', 'code', 'period_closed', 'first_open', case when v_first <= v_today then v_first end));
      end if;
    end if;
    if v_errors <> '[]' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    if v_cash then
      -- ------------------------------------------------------------ paid: an expense voucher, its rate said to the core for this one call
      insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, counter_account_id, currency, exchange_rate, amount, reference, notes, attachment_path,
        created_by, client_request_id, request_hash)
      values (v_id, p_company_id, v_branch, 'expense', 'draft', v_date, v_box.id, v_acc.id, v_cur, case when v_cur = 'SDG' then 1 end, v_amount, v_ref, v_desc, p ->> 'attachment_path', auth.uid(), v_req, v_hash);
      perform set_config('mizan.voucher_rate', case when v_cur = 'USD' then v_rate::text else '' end, true);
      v_post := private.voucher_post_core(p_company_id, v_id, coalesce(v_at, private.sales_rate_at(p_company_id, v_date)), clock_timestamp());
      perform set_config('mizan.voucher_rate', '', true);
      v_warn := case when v_rate is distinct from v_day and v_cur = 'USD' then '[]'::jsonb else v_post -> 'warnings' end;
      select * into strict v_v from public.vouchers v where v.company_id = p_company_id and v.id = v_id;
    else
      -- ------------------------------------------------------------ owed: the bill, its number, its entry
      if v_cur = 'USD' and v_rate = v_day then
        v_age := private.rate_age_minutes(p_company_id, 'USD', v_at);
        if v_age > 1440 then
          v_warn := jsonb_build_array(jsonb_build_object('code', 'RATE_STALE', 'detail', jsonb_build_object('currency', 'USD', 'age_minutes', v_age)));
        end if;
      end if;
      perform private.assert_period_open(p_company_id, v_date);
      perform 1 from public.document_sequences s where s.company_id = p_company_id and s.branch_id = v_branch and s.doc_type = 'journal' for update;
      v_number := private.next_number(p_company_id, v_branch, 'iex');
      v_entry := private.post_journal(p_company_id, v_branch, v_date, 'purchase_expense', v_id,
        'فاتورة مصروف ' || v_number || coalesce(' - ' || v_ref, ''),       -- as an invoice's: the supplier's statement shows it, to who reads no bill and on his paper. The dollars and the words are on the line of the expense
        jsonb_build_array(jsonb_build_object('account_id', v_acc.id, 'currency', 'SDG', 'debit', v_total - v_taxb, 'memo', nullif(concat_ws(' - ', case when v_cur = 'USD' then trim_scale(v_amount) || ' USD' end, v_desc), '')))
        || case when v_taxb > 0 then jsonb_build_array(jsonb_build_object('account_key', 'tax_input', 'currency', 'SDG', 'debit', v_taxb)) else '[]'::jsonb end
        || jsonb_build_array(jsonb_build_object('account_key', 'ap', 'party_type', 'supplier', 'party_id', v_sup.id, 'currency', v_cur, 'exchange_rate', v_rate, 'credit', v_amount + v_tax)));
      insert into public.purchase_expenses (id, company_id, branch_id, number, account_id, supplier_id, currency, amount, tax_amount, exchange_rate, amount_base, tax_base, expense_date, document_date, due_date,
        reference, description, attachment_path, client_request_id, request_hash, journal_entry_id, created_at, created_by)
      values (v_id, p_company_id, v_branch, v_number, v_acc.id, v_sup.id, v_cur, v_amount, v_tax, v_rate, v_total - v_taxb, v_taxb, v_date, v_paper, coalesce(v_due, v_from + v_sup.payment_terms_days),
        v_ref, v_desc, p ->> 'attachment_path', v_req, v_hash, v_entry, clock_timestamp(), auth.uid()) returning * into v_b;
      select b.number into v_number from public.purchase_expenses b where b.company_id = p_company_id and b.supplier_id = v_sup.id and b.status = 'posted' and b.id <> v_id
         and lower(b.reference) = lower(v_ref) and private.can_access_branch(p_company_id, b.branch_id) order by b.created_at limit 1;
      if found then
        v_warn := v_warn || jsonb_build_object('code', 'REFERENCE_REPEATED', 'number', v_number);
      end if;
      perform private.audit_event(p_company_id, 'import_expense_post', 'purchase_expenses', v_id, v_b.number, jsonb_build_object('supplier_id', v_sup.id, 'supplier', v_sup.name, 'account', v_acc.code, 'date', v_date,
        'currency', v_cur, 'amount', v_b.amount, 'tax', v_b.tax_amount, 'exchange_rate', v_b.exchange_rate, 'amount_base', v_b.amount_base, 'tax_base', v_b.tax_base, 'due_date', v_b.due_date, 'entry_id', v_entry));
    end if;
  end if;
  -- the answer from the stored row: the same for a repeat, but for the document's state, which is the one of now
  v_entry := coalesce(v_b.journal_entry_id, v_v.journal_entry_id);
  return jsonb_build_object('document', jsonb_build_object('type', case when v_b.id is null then 'voucher' else 'purchase_expense' end, 'id', coalesce(v_b.id, v_v.id), 'number', coalesce(v_b.number, v_v.number),
        'status', coalesce(v_b.status, v_v.status)), 'entry_id', v_entry,
      'journal_line_id', (select l.id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_entry and l.account_id = coalesce(v_b.account_id, v_v.counter_account_id) and l.debit > 0),
      'date', coalesce(v_b.expense_date, v_v.voucher_date), 'currency', coalesce(v_b.currency, v_v.currency), 'exchange_rate', trim_scale(coalesce(v_b.exchange_rate, v_v.exchange_rate)),
      'amount', coalesce(v_b.amount_base, v_v.amount_base)::numeric(20,2), 'tax', coalesce(v_b.tax_base, 0), 'warnings', v_warn)
    || case when v_b.id is null then '{}'::jsonb else jsonb_build_object('owed', v_b.amount + v_b.tax_amount, 'due_date', v_b.due_date) end
    || case when v_replay then '{"replayed": true}'::jsonb else '{}'::jsonb end;
end $$;
revoke execute on function public.import_expense_post(uuid, jsonb) from public, anon;
grant execute on function public.import_expense_post(uuid, jsonb) to authenticated;

-- ================================================================ public.import_expense_cancel: a bill, today. Its distribution and its payments are held by the triggers of its entry
create function public.import_expense_cancel(p_company_id uuid, p_expense_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(p_reason, E' \t\r\n\u00a0'), '');
  v_errors jsonb := '[]'::jsonb;
  v_b public.purchase_expenses%rowtype;
  v_today date;
  v_rev uuid;
begin
  perform private.authorize(p_company_id, 'purchases.invoice.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_request_id is null then
    v_errors := v_errors || '{"field": "request_id", "code": "required"}'::jsonb;
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when v_reason is null then 'required' else 'too_long' end);
  end if;
  if v_errors <> '[]' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  select * into v_b from public.purchase_expenses b where b.company_id = p_company_id and b.id = p_expense_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.invoice.post', v_b.branch_id);
  perform pg_advisory_xact_lock(hashtextextended('import_expense:' || p_company_id::text || ':' || p_request_id::text, 0));
  perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_b.supplier_id for no key update;
  select * into v_b from public.purchase_expenses b where b.company_id = p_company_id and b.id = p_expense_id for update;
  if v_b.cancel_request_id = p_request_id and v_b.cancelled_by <> auth.uid() then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = '{"field": "request_id"}';
  elsif exists (select 1 from public.purchase_expenses b where b.company_id = p_company_id and (b.client_request_id = p_request_id or b.cancel_request_id = p_request_id and (b.id <> v_b.id or b.cancel_reason <> v_reason)))
     or exists (select 1 from public.vouchers v where v.company_id = p_company_id and v.client_request_id = p_request_id) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "request_id", "code": "conflict"}]}';
  elsif v_b.status = 'cancelled' and v_b.cancel_request_id <> p_request_id then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_b.status)::text;
  elsif v_b.status = 'posted' then
    select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    v_rev := private.reverse_journal(p_company_id, v_b.journal_entry_id, v_today, v_reason);
    update public.purchase_expenses b set status = 'cancelled', updated_at = now(), cancelled_at = now(), cancelled_by = auth.uid(), cancel_date = v_today, cancel_reason = v_reason,
           cancel_request_id = p_request_id, reversal_entry_id = v_rev where b.company_id = p_company_id and b.id = v_b.id;
    perform private.audit_event(p_company_id, 'import_expense_cancel', 'purchase_expenses', v_b.id, v_b.number,
      jsonb_build_object('reason', v_reason, 'date', v_today, 'amount_base', v_b.amount_base, 'tax_base', v_b.tax_base, 'reversal_entry_id', v_rev));
  end if;
  return jsonb_build_object('id', v_b.id, 'number', v_b.number, 'status', 'cancelled', 'reversal_entry_id', coalesce(v_rev, v_b.reversal_entry_id)) || case when v_rev is null then '{"replayed": true}'::jsonb else '{}'::jsonb end;
end $$;
revoke execute on function public.import_expense_cancel(uuid, uuid, text, uuid) from public, anon;
grant execute on function public.import_expense_cancel(uuid, uuid, text, uuid) to authenticated;
