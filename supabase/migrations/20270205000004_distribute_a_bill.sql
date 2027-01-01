-- T013 PR 4b, file 4: a supplier's bill is distributed, and is not cancelled under its distribution. And on the first day of a year a distribution opens the year, as every other document
-- does: it read the periods before asking for it, and refused the day. Safe alone.
set local lock_timeout = '5s';

drop trigger distribution_guard on public.journal_entries;
create trigger distribution_guard before update of status on public.journal_entries for each row
  when (old.status = 'posted' and new.status = 'reversed' and new.source_type in ('manual', 'voucher', 'purchase_expense')) execute function private.distribution_guard();

-- ================================================================ public.expense_distribution_post (latest earlier body: 20270203000004_distribution_post.sql)
create or replace function public.expense_distribution_post(p_company_id uuid, p_distribution jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set jit = off      -- compiling it took longer than running it
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  c_money constant text := '^[0-9]{1,15}(\.[0-9]{1,2})?$';
  p jsonb := jsonb_strip_nulls(p_distribution);
  v_ids uuid[];                                      -- the journal lines
  v_srcs jsonb;
  v_w jsonb;                                         -- the weights
  v_r jsonb;                                         -- what an edit replaces
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_hash text;
  v_d private.expense_distributions%rowtype;
  v_old private.expense_distributions%rowtype;       -- the one an edit replaces
  v_inv public.purchase_invoices%rowtype;
  v_today date;
  v_date date;
  e record;
  v_l record;
  v_s jsonb;
  v_i int := 0;
  v_rem numeric;
  v_amt numeric;
  v_src jsonb := '[]'::jsonb;                        -- the expenses: line, journal line, entry, its number, account and branch, amount, basis
  v_first date;
  v_lines jsonb;                                     -- the invoice's lines: units awaited or kept, and the weight of each basis
  v_live boolean;
  v_sum numeric;
  v_sh jsonb := '[]'::jsonb;                         -- the shares: n (of the expense), line_id, amount
  v_sp jsonb := '{"transit": 0, "inventory": 0, "cogs": 0}';
  v_total numeric;
  v_loss numeric := 0;
  v_back jsonb;
  v_id uuid := gen_random_uuid();
  v_at timestamptz;
  v_number text;
  v_memo text;
  v_jl jsonb;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'purchases.invoice.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  -- ---------------------------------------------------------------- shape: every value is judged before it is cast
  if jsonb_typeof(p) is distinct from 'object' then
    p := '{}';
    v_errors := '[{"field": "distribution", "code": "invalid"}]';
  end if;
  v_srcs := case when jsonb_typeof(p -> 'sources') = 'array' then p -> 'sources' else '[]' end;
  v_w := case when jsonb_typeof(p -> 'weights') = 'array' then p -> 'weights' else '[]' end;
  v_r := p -> 'replaces';
  if v_errors = '[]' then
    select coalesce(jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) || case when q.n > 0 then jsonb_build_object('line', q.n) else '{}'::jsonb end order by q.n, q.k collate "C"), '[]'::jsonb) into v_errors from (
      select 0 as n, k, 'unknown' as c from jsonb_object_keys(p) k where k not in ('request_id', 'invoice_id', 'receipt_note_id', 'distribution_date', 'notes', 'sources', 'weights', 'replaces')
      union all select 0, k, 'required' from unnest(array['request_id', 'invoice_id']) k where not p ? k
      union all select 0, k, 'invalid' from unnest(array['request_id', 'invoice_id', 'receipt_note_id']) k where p ->> k !~* c_uuid
      union all select 0, 'distribution_date', 'invalid' where p ->> 'distribution_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or not pg_input_is_valid(p ->> 'distribution_date', 'date')
      union all select 0, 'notes', 'invalid' where jsonb_typeof(p -> 'notes') <> 'string'
      union all select 0, 'notes', 'too_long' where char_length(btrim(p ->> 'notes')) > 400
      union all select 0, 'sources', 'invalid' where jsonb_array_length(v_srcs) not between 1 and 50
      union all select 0, 'weights', 'invalid' where jsonb_typeof(p -> 'weights') <> 'array' or jsonb_array_length(v_w) > 200
        or exists (select 1 from jsonb_array_elements(v_w) w where case when jsonb_typeof(w) = 'object' then w - array['invoice_line_id', 'weight_kg'] <> '{}' or coalesce(w ->> 'invoice_line_id', '') !~* c_uuid
        or coalesce(w ->> 'weight_kg', '') !~ '^[0-9]{1,13}(\.[0-9]{1,6})?$' or (w ->> 'weight_kg')::numeric = 0 else true end)
      union all select 0, 'replaces', 'invalid' where case when jsonb_typeof(v_r) = 'object' then v_r - array['distribution_id', 'reason'] <> '{}' or coalesce(v_r ->> 'distribution_id', '') !~* c_uuid else v_r is not null end
      union all select 0, 'reason', case when v_r ->> 'reason' is null or btrim(v_r ->> 'reason') = '' then 'required' else 'too_long' end
        where jsonb_typeof(v_r) = 'object' and char_length(btrim(coalesce(v_r ->> 'reason', ''))) not between 1 and 400
      union all select x.n, 'sources', case when jsonb_typeof(x.y) <> 'object' then 'invalid'
          when x.y - array['journal_line_id', 'amount_base', 'basis', 'shares'] <> '{}' then 'unknown'
          when coalesce(x.y ->> 'journal_line_id', '') !~* c_uuid then 'not_found'
          when x.y ->> 'amount_base' !~ c_money or (x.y ->> 'amount_base')::numeric = 0 then 'invalid_amount'
          when coalesce(x.y ->> 'basis', '') not in ('value', 'quantity', 'weight', 'manual') or (x.y ->> 'basis' = 'manual') <> (coalesce(jsonb_typeof(x.y -> 'shares'), '') = 'array') then 'invalid'
          when x.y ->> 'basis' = 'manual' and exists (select 1 from jsonb_array_elements(x.y -> 'shares') h where case when jsonb_typeof(h) = 'object' then h - array['invoice_line_id', 'amount'] <> '{}'
        or coalesce(h ->> 'invoice_line_id', '') !~* c_uuid or coalesce(h ->> 'amount', '') !~ c_money else true end) then 'invalid_amount' end
        from jsonb_array_elements(v_srcs) with ordinality x(y, n)) q where q.c is not null;
  end if;
  if v_errors <> '[]' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the invoice's branch, then the replay of an earlier call of the same request
  select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = (p ->> 'invoice_id')::uuid;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.invoice.post', v_inv.branch_id);
  v_req := (p ->> 'request_id')::uuid;
  v_hash := md5((p - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('expense_distribution:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_d from private.expense_distributions d where d.company_id = p_company_id and d.client_request_id = v_req;
  if found then
    if v_d.created_by <> auth.uid() then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = '{"field": "request_id"}';
    elsif v_d.request_hash <> v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "request_id", "code": "conflict"}]}';
    end if;
  elsif exists (select 1 from private.expense_distributions d where d.company_id = p_company_id and d.cancel_request_id = v_req) then       -- the id of an earlier cancel
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "request_id", "code": "conflict"}]}';
  else
    -- -------------------------------------------------------------- the other locks
    select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_inv.id for update;
    perform private.authorize(p_company_id, 'purchases.invoice.post', v_inv.branch_id);      -- a draft may have moved
    if v_r is not null then
      select * into v_old from private.expense_distributions d where d.company_id = p_company_id and d.invoice_id = v_inv.id and d.id = (v_r ->> 'distribution_id')::uuid for update;
      if not found then
        raise exception using errcode = 'P0001', message = 'NOT_FOUND';
      elsif v_old.status <> 'posted' then
        raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_old.status)::text;
      end if;
    end if;
    if v_inv.status <> 'posted' or v_inv.receipt_mode <> 'later' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'invoice_id')
        || case when v_inv.status <> 'posted' then jsonb_build_object('code', 'not_posted', 'status', v_inv.status) else '{"code": "immediate"}'::jsonb end))::text;
    end if;
    v_ids := array(select (y ->> 'journal_line_id')::uuid from jsonb_array_elements(v_srcs) y);
    perform 1 from public.journal_entries x where x.company_id = p_company_id and x.id in (select l.entry_id from public.journal_lines l where l.id = any (v_ids)) order by x.id for no key update;
    perform 1 from public.accounts a where a.company_id = p_company_id and a.import_basis is not null and a.id in (select l.account_id from public.journal_lines l where l.id = any (v_ids)) order by a.id for no key update;
    perform private.purchase_goods_lock(p_company_id, v_inv.id);

    -- -------------------------------------------------------------- what is refused, all of it together
    select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    v_date := coalesce((p ->> 'distribution_date')::date, v_today);
    if exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = v_inv.branch_id and not b.is_active) then
      v_errors := v_errors || '{"field": "invoice_id", "code": "branch_inactive"}'::jsonb;
    end if;
    if p ->> 'receipt_note_id' is not null and not exists (select 1 from public.receipt_notes n where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.id = (p ->> 'receipt_note_id')::uuid) then
      v_errors := v_errors || '{"field": "receipt_note_id", "code": "not_found"}'::jsonb;
    end if;
    -- the lines: what is awaited or kept of each, and its weight by every basis, to ten decimals
    select jsonb_agg(jsonb_build_object('id', q.id, 'n', q.line_no, 'item', q.name_ar, 'u', q.u, 'value', round(round(q.net * q.u, 20) / q.ordered_qty, 10), 'quantity', q.u,
        'weight', round(round(q.kg * q.u, 20) / q.ordered_qty, 10)) order by q.line_no), coalesce(bool_or(q.u > 0), false) into v_lines, v_live
      from (select l.id, l.line_no, it.name_ar, l.net, x.ordered_qty, coalesce((w.y ->> 'weight_kg')::numeric, x.weight_kg, it.weight_kg * x.ordered_qty) as kg,
        x.open_qty + x.received_qty - (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b where b.company_id = p_company_id and b.original_line_id = l.id) as u
        from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id join public.items it on it.company_id = x.company_id and it.id = x.item_id
        left join lateral (select y from jsonb_array_elements(v_w) y where (y ->> 'invoice_line_id')::uuid = l.id limit 1) w on true
        where x.company_id = p_company_id and x.invoice_id = v_inv.id) q;
    if (select count(distinct l ->> 'id') < count(*) from jsonb_array_elements(v_w) y left join jsonb_array_elements(v_lines) l on l ->> 'id' = lower(y ->> 'invoice_line_id')) then
      v_errors := v_errors || '{"field": "weights", "code": "invalid"}'::jsonb;
    elsif v_live and exists (select 1 from jsonb_array_elements(v_srcs) y where y ->> 'basis' = 'weight') then
      select v_errors || coalesce(jsonb_agg(jsonb_build_object('field', 'weights', 'code', 'weight_required', 'invoice_line_id', l -> 'id', 'item', l -> 'item') order by (l ->> 'n')::int), '[]'::jsonb) into v_errors
        from jsonb_array_elements(v_lines) l where (l ->> 'u')::numeric > 0 and l ->> 'weight' is null;
    end if;
    for v_s, v_i in select x.y, x.n from jsonb_array_elements(v_srcs) with ordinality x(y, n) order by x.n loop
      select l.id, l.debit, l.account_id, l.branch_id, x.id as entry_id, x.number, x.entry_date, x.status, x.source_type, a.code, a.import_basis, b.is_active, b.code as branch into v_l
        from public.journal_lines l join public.journal_entries x on x.company_id = l.company_id and x.id = l.entry_id join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
        join public.branches b on b.company_id = l.company_id and b.id = l.branch_id
       where l.company_id = p_company_id and l.id = (v_s ->> 'journal_line_id')::uuid and private.can_access_branch(p_company_id, l.branch_id);
      v_k := case when v_l.id is null then 'not_found' when exists (select 1 from jsonb_array_elements(v_src) y where (y ->> 'line')::uuid = v_l.id) then 'duplicate' when v_l.status <> 'posted' then 'not_posted'
        when v_l.source_type not in ('manual', 'voucher'/*T13-4b>*/, 'purchase_expense'/*<T13-4b*/) or v_l.debit = 0 or v_l.import_basis is null then 'not_import_account' when not v_l.is_active then 'branch_inactive' end;
      if v_k is not null then
        v_errors := v_errors || jsonb_build_object('field', 'sources', 'line', v_i, 'code', v_k);
        continue;
      end if;
      select trim_scale(v_l.debit - coalesce(sum(s.amount_base), 0)) into v_rem from private.expense_distribution_sources s join private.expense_distributions d on d.company_id = s.company_id and d.id = s.distribution_id
       where s.company_id = p_company_id and s.journal_line_id = v_l.id and d.status = 'posted' and d.id is distinct from v_old.id;
      v_amt := coalesce((v_s ->> 'amount_base')::numeric, v_rem);
      v_src := v_src || jsonb_build_object('n', v_i, 'line', v_l.id, 'entry', v_l.entry_id, 'number', v_l.number, 'at', v_l.entry_date, 'acc', v_l.account_id, 'code', v_l.code, 'br', v_l.branch_id, 'brc', v_l.branch,
        'amount', v_amt, 'basis', v_s ->> 'basis');
      if v_rem <= 0 or v_amt > v_rem then
        v_errors := v_errors || jsonb_build_object('field', 'sources', 'line', v_i, 'code', 'exceeds_remaining', 'remaining', v_rem);
        continue;
      end if;
      -- its shares
      if v_s ->> 'basis' = 'manual' then
        select coalesce(sum((h ->> 'amount')::numeric), 0), count(distinct lower(h ->> 'invoice_line_id')) < count(*)
        or coalesce(bool_or(not exists (select 1 from jsonb_array_elements(v_lines) l where l ->> 'id' = lower(h ->> 'invoice_line_id') and (l ->> 'u')::numeric > 0)), false) as bad into e from jsonb_array_elements(v_s -> 'shares') h;
        v_k := case when e.bad or not v_live and jsonb_array_length(v_s -> 'shares') > 0 then 'share_line' when v_live and e.coalesce <> v_amt then 'sum_mismatch' end;
        if v_k is not null then
          v_errors := v_errors || (jsonb_build_object('field', 'sources', 'line', v_i, 'code', v_k) || case v_k when 'sum_mismatch' then jsonb_build_object('sum', e.coalesce, 'amount', v_amt) else '{}'::jsonb end);
        end if;
        v_sh := v_sh || (select coalesce(jsonb_agg(jsonb_build_object('n', v_i, 'line_id', lower(h ->> 'invoice_line_id'), 'amount', h -> 'amount')), '[]'::jsonb) from jsonb_array_elements(v_s -> 'shares') h);
      elsif v_live then
        -- down to the piastre; the piastres left one each to the largest fractions, then the lines' order. Whole numbers only: div and mod are exact
        select sum((l ->> (v_s ->> 'basis'))::numeric) into v_sum from jsonb_array_elements(v_lines) l where (l ->> 'u')::numeric > 0;
        if v_sum = 0 then
          v_errors := v_errors || jsonb_build_object('field', 'sources', 'line', v_i, 'code', 'no_basis');
        elsif v_sum > 0 then
          select v_sh || jsonb_agg(jsonb_build_object('n', v_i, 'line_id', q.id, 'amount', (q.f + case when q.rn <= v_amt * 100 - q.sf then 1 else 0 end) / 100) order by q.ln) into v_sh
        from (select z.*, row_number() over (order by z.m desc, z.ln) as rn, sum(z.f) over () as sf
        from (select l ->> 'id' as id, (l ->> 'n')::int as ln, div(v_amt * 100 * w.w, v_sum) as f, mod(v_amt * 100 * w.w, v_sum) as m
        from jsonb_array_elements(v_lines) l cross join lateral (select (l ->> (v_s ->> 'basis'))::numeric as w) w where (l ->> 'u')::numeric > 0) z) q;
        end if;
      end if;
    end loop;
    -- the day: no past day may go wrong. One refusal, of the latest floor: that day answers the others
    if v_old.id is not null and v_date <> v_today then
      v_errors := v_errors || '{"field": "distribution_date", "code": "edit_today"}'::jsonb;
    elsif v_date > v_today then
      v_errors := v_errors || '{"field": "distribution_date", "code": "future"}'::jsonb;
    else
      select q.x into v_k from (
        select 1 as n, v_inv.invoice_date as at, jsonb_build_object('code', 'before_invoice', 'invoice_date', v_inv.invoice_date) as x
        union all select 2, (y ->> 'at')::date, jsonb_build_object('code', 'before_expense', 'date', y -> 'at', 'number', y -> 'number') from jsonb_array_elements(v_src) y
        union all select 3, d.cancel_date, jsonb_build_object('code', 'before_cancel', 'date', d.cancel_date, 'number', y -> 'number') from jsonb_array_elements(v_src) y
        join private.expense_distribution_sources s on s.company_id = p_company_id and s.journal_line_id = (y ->> 'line')::uuid join private.expense_distributions d on d.company_id = s.company_id and d.id = s.distribution_id
        union all select 4, n.note_date, jsonb_build_object('code', 'before_receipt', 'note_date', n.note_date, 'number', n.number) from public.receipt_notes n where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.status = 'posted'
        union all select 5, v.event_date, jsonb_build_object('code', 'before_cost_change', 'date', v.event_date)
        from private.purchase_last_value_event(p_company_id, (select array_agg((l ->> 'id')::uuid) from jsonb_array_elements(v_lines) l)) v) q
       where q.at > v_date order by q.at desc, q.n, q.x ->> 'number' limit 1;
      if found then
        v_errors := v_errors || (v_k::jsonb || '{"field": "distribution_date"}');
      end if;
    end if;
    -- the account itself: it holds what is taken, that day and on every later one (a credit by hand may have emptied it); an edit gives its own back first
    if v_errors = '[]' then
      select coalesce(jsonb_agg(jsonb_build_object('field', 'sources', 'line', q.n, 'code', 'exceeds_balance', 'account', q.code, 'balance', greatest(trim_scale(q.least), 0)) order by q.n), '[]'::jsonb) into v_errors
        from (select g.*, (select min(b.b) from (select sum(sum(l.debit - l.credit)) over (order by l.entry_date) as b, l.entry_date as at, lead(l.entry_date) over (order by l.entry_date) as nx
        from public.journal_lines l where l.company_id = p_company_id and l.account_id = g.acc and l.branch_id = g.br
        and l.entry_id <> all (array(select x.id from public.journal_entries x where x.company_id = p_company_id and x.source_type = 'year_close' and x.status = 'posted')) group by l.entry_date) b where b.nx is null or b.nx > v_date)
        + coalesce((select sum(s.amount_base) from private.expense_distribution_sources s join public.journal_lines l on l.company_id = s.company_id and l.id = s.journal_line_id
        where s.company_id = p_company_id and s.distribution_id = v_old.id and l.account_id = g.acc and l.branch_id = g.br), 0) as least
        from (select (y ->> 'acc')::uuid as acc, (y ->> 'br')::uuid as br, y ->> 'code' as code, min((y ->> 'n')::int) as n, sum((y ->> 'amount')::numeric) as taken from jsonb_array_elements(v_src) y group by 1, 2, 3) g) q
       where q.taken > q.least;
    end if;
    -- a closed day, last: the first open one from there to today, if there is one
    if v_errors = '[]' then
/*T13-4b>*/      perform private.ensure_fiscal_year(p_company_id, v_date);       -- a year that nobody has posted in yet is opened first: the day's own, and today's
      perform private.ensure_fiscal_year(p_company_id, v_today);
/*<T13-4b*/
      select min(greatest(f.start_date, v_date)) into v_first from public.fiscal_periods f where f.company_id = p_company_id and f.status = 'open' and f.end_date >= v_date;
      if v_first is distinct from v_date then
        v_errors := jsonb_build_array(jsonb_build_object('field', 'distribution_date', 'code', 'period_closed', 'first_open', case when v_first <= v_today then v_first end));
      end if;
    end if;
    if v_errors <> '[]' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;

    -- -------------------------------------------------------------- the undo of an edit, the spread, the entry, the rows, the events
    if v_old.id is not null then
      v_back := private.expense_distribution_undo(p_company_id, v_old.id, btrim(v_r ->> 'reason'), v_req, v_today);
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    v_at := clock_timestamp();
    v_total := (select sum((y ->> 'amount')::numeric) from jsonb_array_elements(v_src) y);
    if v_live then
      update public.purchase_line_receipts x set weight_kg = (y ->> 'weight_kg')::numeric, updated_at = now() from jsonb_array_elements(v_w) y
       where x.company_id = p_company_id and x.line_id = (y ->> 'invoice_line_id')::uuid and x.weight_kg is distinct from (y ->> 'weight_kg')::numeric;
      v_sp := private.purchase_value_spread(p_company_id, v_inv.id, 'expense_distribution', v_id,
        (select jsonb_agg(jsonb_build_object('line_id', q.id, 'amount', q.a)) from (select h ->> 'line_id' as id, sum((h ->> 'amount')::numeric) as a from jsonb_array_elements(v_sh) h group by 1) q), 'expense', 1, v_date);
    else
      v_loss := v_total;
    end if;
    perform 1 from public.document_sequences s where s.company_id = p_company_id and s.branch_id = v_inv.branch_id and s.doc_type = 'journal' for update;
    v_number := private.next_number(p_company_id, v_inv.branch_id, 'exd');
    v_memo := 'توزيع مصاريف ' || v_number || ' - فاتورة ' || v_inv.number;
    select jsonb_agg(q.l || jsonb_build_object('currency', 'SDG', 'memo', v_memo) order by q.n, q.c, q.b) into v_jl
      from (select d.n, '' as c, '' as b, d.l || jsonb_build_object('branch_id', v_inv.branch_id, 'debit', d.a) as l
        from (values (1, jsonb_build_object('account_id', v_inv.transit_account_id), (v_sp ->> 'transit')::numeric), (2, '{"account_key": "inventory"}', (v_sp ->> 'inventory')::numeric),
        (3, '{"account_key": "cogs"}', (v_sp ->> 'cogs')::numeric), (4, '{"account_key": "inventory_loss"}', v_loss)) d(n, l, a) where d.a > 0
        union all
        select 5, y ->> 'code', y ->> 'brc', jsonb_build_object('account_id', y -> 'acc', 'branch_id', y -> 'br', 'credit', sum((y ->> 'amount')::numeric)) from jsonb_array_elements(v_src) y group by y -> 'acc', y -> 'br', y ->> 'code', y ->> 'brc') q;
    v_entry := private.post_journal(p_company_id, v_inv.branch_id, v_date, 'expense_distribution', v_id, v_memo, v_jl);
    insert into private.expense_distributions (id, company_id, branch_id, invoice_id, receipt_note_id, number, distribution_date, amount_base, transit_amount, inventory_amount, cogs_amount, loss_amount, replaces_id, notes,
        client_request_id, request_hash, journal_entry_id, created_at, created_by)
    values (v_id, p_company_id, v_inv.branch_id, v_inv.id, (p ->> 'receipt_note_id')::uuid, v_number, v_date, v_total, (v_sp ->> 'transit')::numeric, (v_sp ->> 'inventory')::numeric, (v_sp ->> 'cogs')::numeric, v_loss,
        v_old.id, nullif(btrim(p ->> 'notes'), ''), v_req, v_hash, v_entry, v_at, auth.uid()) returning * into v_d;
    insert into private.expense_distribution_sources (company_id, distribution_id, line_no, journal_line_id, entry_id, amount_base, basis)
    select p_company_id, v_id, (y ->> 'n')::int, (y ->> 'line')::uuid, (y ->> 'entry')::uuid, (y ->> 'amount')::numeric, y ->> 'basis' from jsonb_array_elements(v_src) y;
    insert into private.expense_distribution_shares (company_id, source_id, invoice_line_id, amount)
    select p_company_id, s.id, (h ->> 'line_id')::uuid, (h ->> 'amount')::numeric from jsonb_array_elements(v_sh) h join private.expense_distribution_sources s on s.company_id = p_company_id and s.distribution_id = v_id and s.line_no = (h ->> 'n')::int;
    -- the post's event first: the log draws a transaction as the first of two equal events
    perform private.audit_event(p_company_id, 'expense_distribution_post', 'purchase_invoices', v_inv.id, v_number,
      jsonb_build_object('distribution_id', v_id, 'invoice_number', v_inv.number, 'date', v_date, 'amount', v_d.amount_base, 'transit', v_d.transit_amount, 'inventory', v_d.inventory_amount, 'cogs', v_d.cogs_amount, 'loss', v_d.loss_amount,
        'expenses', (select string_agg(q.number, ', ' order by q.n) from (select y ->> 'number' as number, min((y ->> 'n')::int) as n from jsonb_array_elements(v_src) y group by 1) q),
        'sources', (select jsonb_agg(jsonb_build_object('entry', y -> 'number', 'account', y -> 'code', 'amount', (y ->> 'amount')::numeric(20,2), 'basis', y -> 'basis') order by (y ->> 'n')::int) from jsonb_array_elements(v_src) y),
        'replaces', v_old.number, 'reason', v_back -> 'reason'));
    if v_old.id is not null then
      perform private.audit_event(p_company_id, 'expense_distribution_cancel', 'purchase_invoices', v_inv.id, v_old.number, v_back || jsonb_build_object('replaced_by', v_number));
    end if;
  end if;
  return jsonb_build_object('id', v_d.id, 'number', v_d.number, 'status', v_d.status, 'invoice_id', v_d.invoice_id, 'branch_id', v_d.branch_id, 'distribution_date', v_d.distribution_date, 'amount', v_d.amount_base,
      'transit', v_d.transit_amount, 'inventory', v_d.inventory_amount, 'cogs', v_d.cogs_amount, 'loss', v_d.loss_amount, 'entry_id', v_d.journal_entry_id, 'replaces_id', v_d.replaces_id,
      'lines', (select coalesce(jsonb_agg(jsonb_build_object('invoice_line_id', q.id, 'amount', q.a) order by q.n), '[]'::jsonb)
        from (select h.invoice_line_id as id, l.line_no as n, sum(h.amount) as a from private.expense_distribution_shares h join private.expense_distribution_sources s on s.company_id = h.company_id and s.id = h.source_id
        join public.purchase_invoice_lines l on l.company_id = h.company_id and l.id = h.invoice_line_id where h.company_id = p_company_id and s.distribution_id = v_d.id group by 1, 2) q),
      'warnings', case when v_d.loss_amount > 0 then '[{"code": "NOTHING_ARRIVED"}]'::jsonb else '[]'::jsonb end)
    || case when v_at is null then '{"replayed": true}'::jsonb else '{}'::jsonb end;
end $$;

-- ================================================================ public.report_unallocated_import_expenses (latest earlier body: 20270203000005_distribution_reads.sql)
create or replace function public.report_unallocated_import_expenses(p_company_id uuid, p_filters jsonb default '{}')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  f jsonb := jsonb_strip_nulls(case when jsonb_typeof(p_filters) = 'object' then p_filters end);
  v_errors jsonb;
  v_from date;
  v_to date;
  v_like text;
  v_branches uuid[];
  v_all boolean;
  v_out jsonb;
begin
  perform private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if not private.has_permission(p_company_id, 'purchases.invoice.post') then
    perform private.authorize(p_company_id, 'accounting.period.close', null, false);
  end if;
  select jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) order by q.k) into v_errors from (
    select 'filters' as k, 'invalid' as c where f is null
    union all select k, case when k in ('date_from', 'date_to', 'account_id', 'search', 'order', 'limit', 'offset') then 'invalid' else 'unknown' end from jsonb_each(f) e(k, v)
     where case when k in ('date_from', 'date_to') then jsonb_typeof(v) <> 'string' or v #>> '{}' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or not pg_input_is_valid(v #>> '{}', 'date')
        when k = 'account_id' then jsonb_typeof(v) <> 'string' or not pg_input_is_valid(v #>> '{}', 'uuid') when k = 'search' then jsonb_typeof(v) <> 'string' or char_length(v #>> '{}') > 100
        when k = 'order' then v not in ('"newest"', '"oldest"') when k = 'limit' then v #>> '{}' !~ '^[0-9]{1,3}$' or (v #>> '{}')::int not between 1 and 200 when k = 'offset' then v #>> '{}' !~ '^[0-9]{1,7}$' else true end) q;
  if v_errors is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_from := (f ->> 'date_from')::date;
  v_to := coalesce((f ->> 'date_to')::date, (select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date from public.companies c where c.id = p_company_id));
  v_like := '%' || replace(replace(replace(btrim(f ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%';
  select coalesce(array_agg(b.id) filter (where private.can_access_branch(p_company_id, b.id)), '{}'), bool_and(private.can_access_branch(p_company_id, b.id)) into v_branches, v_all from public.branches b where b.company_id = p_company_id;
  with l as materialized (
    select l.id, l.debit, l.credit, l.entry_date, l.entry_id, l.account_id, l.branch_id, l.currency, l.amount_currency, e.number, /*T13-4b was "e.description"*/case when e.source_type = 'purchase_expense' then concat_ws(' - ', e.description, l.memo) else e.description end as description/*<T13-4b*/, e.source_type, e.source_id, a.code, a.name_ar, a.name_en, a.import_basis
      from public.accounts a join public.journal_lines l on l.company_id = a.company_id and l.account_id = a.id join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where a.company_id = p_company_id and a.import_basis is not null and (f ->> 'account_id' is null or a.id = (f ->> 'account_id')::uuid)
       and l.entry_date <= v_to and l.branch_id = any (v_branches) and e.source_type <> 'year_close'),
  used as (select s.journal_line_id, sum(s.amount_base) as used from private.expense_distribution_sources s join private.expense_distributions d on d.company_id = s.company_id and d.id = s.distribution_id
        where s.company_id = p_company_id and d.distribution_date <= v_to and (d.cancel_date is null or d.cancel_date > v_to) group by 1),
  held as (select q.account_id, q.branch_id, q.b + least((select min(z.s) from (select sum(sum(x.debit - x.credit)) over (order by x.entry_date) as s from public.journal_lines x       -- as the post: that day and later
         where f ->> 'date_to' is null and x.company_id = p_company_id and x.account_id = q.account_id and x.branch_id = q.branch_id and x.entry_date > v_to
           and x.entry_id <> all (array(select y.id from public.journal_entries y where y.company_id = p_company_id and y.source_type = 'year_close' and y.status = 'posted')) group by x.entry_date) z), 0) as b
        from (select l.account_id, l.branch_id, sum(l.debit - l.credit) as b from l group by 1, 2) q),
  o as (select l.*, coalesce(u.used, 0) as used, l.debit - coalesce(u.used, 0) as remaining,
        v_like is null or l.number ilike v_like or l.description ilike v_like or l.code like v_like or l.name_ar ilike v_like or l.name_en ilike v_like as hit
          from l left join used u on u.journal_line_id = l.id
         where l.debit > coalesce(u.used, 0) and l.source_type in ('manual', 'voucher'/*T13-4b>*/, 'purchase_expense'/*<T13-4b*/) and (v_from is null or l.entry_date >= v_from)
        and not exists (select 1 from public.journal_entries x where x.company_id = p_company_id and x.reversal_of = l.entry_id and x.entry_date <= v_to)),
  t as (select count(*) as n, count(*) filter (where o.hit) as found, coalesce(sum(o.remaining), 0) as remaining, (select coalesce(sum(l.debit - l.credit), 0) from l where v_from is null or l.entry_date >= v_from) as net from o),
  page as (select o.*, row_number() over (order by case when f ->> 'order' = 'oldest' then o.entry_date end, o.entry_date desc, o.number desc, o.id) as rn from o where o.hit
        order by rn limit coalesce((f ->> 'limit')::int, 50) offset coalesce((f ->> 'offset')::int, 0))
  select jsonb_build_object('count', t.n, 'found', t.found, 'remaining', trim_scale(t.remaining), 'other', trim_scale(t.net - t.remaining), 'net', trim_scale(t.net), 'date_from', v_from, 'date_to', v_to, 'all_branches', coalesce(v_all, true),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('journal_line_id', g.id, 'entry_id', g.entry_id, 'number', g.number, 'date', g.entry_date, 'source_type', g.source_type, 'source_id', g.source_id, 'account_id', g.account_id,
        'code', g.code, 'name_ar', g.name_ar, 'name_en', g.name_en, 'basis', g.import_basis, 'branch_id', g.branch_id, 'branch', b.name_ar, 'description', g.description, 'currency', g.currency,
        'amount_currency', trim_scale(g.amount_currency), 'amount', trim_scale(g.debit), 'distributed', g.used, 'remaining', trim_scale(g.remaining), 'available', trim_scale(greatest(least(g.remaining, h.b), 0)),
        'tax', private.expense_entry_tax(p_company_id, g.entry_id, g.branch_id)) order by g.rn), '[]'::jsonb)
        from page g join public.branches b on b.company_id = p_company_id and b.id = g.branch_id join held h on h.account_id = g.account_id and h.branch_id = g.branch_id)) into v_out from t;
  return v_out;
end $$;
