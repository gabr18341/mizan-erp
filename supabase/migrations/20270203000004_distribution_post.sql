-- T013 PR 4a, file 4: distribute expenses already recorded over a shipment, edit, cancel. The app of before calls none of it: safe alone.
--  A. An expense is a journal LINE: a debit on an import account of a posted journal or voucher. It is never touched; what is left of it is its debit less what standing
--     distributions took. Its account must hold what is taken, on the day of the distribution and on every later one.
--  B. Each expense is shared over the lines by what is awaited or kept of them, to the piastre; what each line takes of all of them is spread ONCE (private.purchase_value_spread).
--     Nothing awaited or kept: a loss (5113).
--  C. An edit is the undo and a new post in one transaction, both today, by today's stock. The undo brings each part back from where it is now (private.purchase_value_unspread).
--  D. Locks: the request, the invoice, the distribution, the entries, their accounts, the items, the lines, the sequences journal then EXD.
set local lock_timeout = '5s';

-- ================================================================ private.expense_distribution_undo: two callers, the cancel and the edit, which hold the invoice, its items and lines
-- and the distribution's row; it returns the facts of the cancel's event, and its caller writes it
create function private.expense_distribution_undo(p_company uuid, p_id uuid, p_reason text, p_request uuid, p_date date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d private.expense_distributions%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_c record;
  v_now jsonb;
  v_rev uuid;
  v_adj uuid;
  v_jl jsonb;
begin
  select * into strict v_d from private.expense_distributions d where d.company_id = p_company and d.id = p_id;
  select * into strict v_inv from public.purchase_invoices i where i.company_id = p_company and i.id = v_d.invoice_id;
  -- a later claim was reckoned on it; when a return or a credit stands after the claim, the claim cannot be cancelled either
  select c.number, exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company and s.claim_id = c.id and s.status = 'posted') as settled,
         exists (select 1 from public.purchase_returns x join public.journal_entries e on e.company_id = x.company_id and e.id = x.journal_entry_id
                  where x.company_id = p_company and x.original_invoice_id = c.invoice_id and x.kind in ('goods', 'price_credit') and e.posted_at > c.created_at) as fixed
    into v_c from public.purchase_claims c where c.company_id = p_company and c.invoice_id = v_d.invoice_id and c.status <> 'cancelled' and c.created_at > v_d.created_at order by c.created_at desc limit 1;
  if found then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = (jsonb_build_object('reason', 'has_claims', 'number', v_c.number, 'settled', v_c.settled) || case when v_c.fixed then '{"fixed": true}'::jsonb else '{}'::jsonb end)::text;
  end if;
  if exists (select 1 from public.branches b where b.company_id = p_company and b.id = v_d.branch_id and not b.is_active) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'branch_inactive', 'branch_id', v_d.branch_id)::text;
  end if;
  perform private.assert_period_open(p_company, p_date);
  v_now := private.purchase_value_unspread(p_company, 'expense_distribution', p_id, p_date);
  v_rev := private.reverse_journal(p_company, v_d.journal_entry_id, p_date, p_reason);
  select jsonb_agg(q.l || jsonb_build_object('currency', 'SDG', 'branch_id', v_d.branch_id, case when q.dr > 0 then 'debit' else 'credit' end, abs(q.dr)) order by q.dr < 0, q.n) into v_jl
    from (values (1, jsonb_build_object('account_id', v_inv.transit_account_id), v_d.transit_amount - (v_now ->> 'transit')::numeric), (2, '{"account_key": "inventory"}', v_d.inventory_amount - (v_now ->> 'inventory')::numeric),
                 (3, '{"account_key": "cogs"}', v_d.cogs_amount - (v_now ->> 'cogs')::numeric)) q(n, l, dr) where q.dr <> 0;
  if v_jl is not null then
    v_adj := private.post_journal(p_company, v_d.branch_id, p_date, 'expense_distribution_adjust', p_id, 'فرق تكلفة إلغاء توزيع ' || v_d.number, v_jl);
  end if;
  update private.expense_distributions d set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), cancel_date = p_date, cancel_reason = p_reason, cancel_request_id = p_request,
         reversal_entry_id = v_rev, adjust_entry_id = v_adj where d.company_id = p_company and d.id = p_id;
  return jsonb_build_object('distribution_id', p_id, 'invoice_number', v_inv.number, 'date', p_date, 'amount', v_d.amount_base, 'transit', (v_now ->> 'transit')::numeric(20,2),
    'inventory', (v_now ->> 'inventory')::numeric(20,2), 'cogs', (v_now ->> 'cogs')::numeric(20,2), 'loss', v_d.loss_amount, 'reason', p_reason);
end $$;
revoke execute on function private.expense_distribution_undo(uuid, uuid, text, uuid, date) from public, anon, authenticated;

-- ================================================================ public.expense_distribution_post
create function public.expense_distribution_post(p_company_id uuid, p_distribution jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  c_money constant text := '^[0-9]{1,15}(\.[0-9]{1,2}0*)?$';
  p jsonb := p_distribution;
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
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "distribution", "code": "invalid"}]}';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('field', q.k, 'code', q.c) order by q.k collate "C"), '[]'::jsonb) into v_errors from (
    select k, 'unknown' as c from jsonb_object_keys(p) k where k not in ('request_id', 'invoice_id', 'receipt_note_id', 'distribution_date', 'notes', 'sources', 'weights', 'replaces')
    union all select k, case when coalesce(jsonb_typeof(p -> k), 'null') = 'null' then 'required' else 'invalid' end from unnest(array['request_id', 'invoice_id']) k
               where jsonb_typeof(p -> k) is distinct from 'string' or p ->> k !~* c_uuid
    union all select 'receipt_note_id', 'invalid' where jsonb_typeof(p -> 'receipt_note_id') <> 'null' and (jsonb_typeof(p -> 'receipt_note_id') <> 'string' or p ->> 'receipt_note_id' !~* c_uuid)
    union all select 'distribution_date', 'invalid' where jsonb_typeof(p -> 'distribution_date') <> 'null' and (jsonb_typeof(p -> 'distribution_date') <> 'string' or p ->> 'distribution_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
                                                                                                             or not pg_input_is_valid(p ->> 'distribution_date', 'date'))
    union all select 'notes', case when jsonb_typeof(p -> 'notes') = 'string' then 'too_long' else 'invalid' end where jsonb_typeof(p -> 'notes') <> 'null' and (jsonb_typeof(p -> 'notes') <> 'string' or char_length(btrim(p ->> 'notes')) > 400)
    union all select 'sources', 'invalid' where jsonb_typeof(p -> 'sources') is distinct from 'array' or jsonb_array_length(p -> 'sources') not between 1 and 50
    union all select 'weights', 'invalid' where jsonb_typeof(p -> 'weights') not in ('null', 'array') or jsonb_typeof(p -> 'weights') = 'array' and jsonb_array_length(p -> 'weights') > 200
    union all select 'replaces', 'invalid' where jsonb_typeof(p -> 'replaces') <> 'null' and (jsonb_typeof(p -> 'replaces') <> 'object' or (p -> 'replaces') - array['distribution_id', 'reason'] <> '{}'
                                                   or jsonb_typeof(p #> '{replaces,distribution_id}') is distinct from 'string' or p #>> '{replaces,distribution_id}' !~* c_uuid)) q;
  if jsonb_typeof(p -> 'replaces') = 'object' and (jsonb_typeof(p #> '{replaces,reason}') is distinct from 'string' or char_length(btrim(p #>> '{replaces,reason}')) not between 1 and 400) then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when char_length(btrim(p #>> '{replaces,reason}')) > 400 then 'too_long' else 'required' end);
  end if;
  if jsonb_typeof(p -> 'sources') = 'array' then
    for v_s, v_i in select x.y, x.n from jsonb_array_elements(p -> 'sources') with ordinality x(y, n) order by x.n loop
      v_k := case
        when jsonb_typeof(v_s) <> 'object' then 'invalid'
        when v_s - array['journal_line_id', 'amount_base', 'basis', 'shares'] <> '{}' then 'unknown'
        when jsonb_typeof(v_s -> 'journal_line_id') is distinct from 'string' or v_s ->> 'journal_line_id' !~* c_uuid then 'not_found'
        when jsonb_typeof(v_s -> 'amount_base') not in ('null', 'number') or jsonb_typeof(v_s -> 'amount_base') = 'number' and (v_s ->> 'amount_base' !~ c_money or (v_s ->> 'amount_base')::numeric = 0) then 'invalid_amount'
        when coalesce(v_s ->> 'basis', '') not in ('value', 'quantity', 'weight', 'manual') or (v_s ->> 'basis' = 'manual') <> (jsonb_typeof(v_s -> 'shares') is not distinct from 'array') then 'invalid'
        when v_s ->> 'basis' = 'manual' and exists (select 1 from jsonb_array_elements(v_s -> 'shares') h where jsonb_typeof(h) <> 'object' or h - array['invoice_line_id', 'amount'] <> '{}'
               or jsonb_typeof(h -> 'invoice_line_id') is distinct from 'string' or h ->> 'invoice_line_id' !~* c_uuid or jsonb_typeof(h -> 'amount') is distinct from 'number' or h ->> 'amount' !~ c_money) then 'invalid_amount' end;
      if v_k is not null then
        v_errors := v_errors || jsonb_build_object('field', 'sources', 'line', v_i, 'code', v_k);
      end if;
    end loop;
  end if;
  if jsonb_typeof(p -> 'weights') = 'array' and exists (select 1 from jsonb_array_elements(p -> 'weights') w where jsonb_typeof(w) <> 'object' or w - array['invoice_line_id', 'weight_kg'] <> '{}'
       or jsonb_typeof(w -> 'invoice_line_id') is distinct from 'string' or w ->> 'invoice_line_id' !~* c_uuid or jsonb_typeof(w -> 'weight_kg') is distinct from 'number'
       or w ->> 'weight_kg' !~ '^[0-9]{1,13}(\.[0-9]{1,6}0*)?$' or (w ->> 'weight_kg')::numeric = 0) then
    v_errors := v_errors || '{"field": "weights", "code": "invalid"}'::jsonb;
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
  else
    -- -------------------------------------------------------------- the other locks
    select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_inv.id for update;
    perform private.authorize(p_company_id, 'purchases.invoice.post', v_inv.branch_id);      -- a draft may have moved
    if jsonb_typeof(p -> 'replaces') = 'object' then
      select * into v_old from private.expense_distributions d where d.company_id = p_company_id and d.invoice_id = v_inv.id and d.id = (p #>> '{replaces,distribution_id}')::uuid for update;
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
    perform 1 from public.journal_entries x where x.company_id = p_company_id
       and x.id in (select l.entry_id from public.journal_lines l where l.company_id = p_company_id and l.id in (select (y ->> 'journal_line_id')::uuid from jsonb_array_elements(p -> 'sources') y)) order by x.id for no key update;
    perform 1 from public.accounts a where a.company_id = p_company_id and a.import_basis is not null
       and a.id in (select l.account_id from public.journal_lines l where l.company_id = p_company_id and l.id in (select (y ->> 'journal_line_id')::uuid from jsonb_array_elements(p -> 'sources') y)) order by a.id for no key update;
    perform private.lock_items((select array_agg(distinct x.item_id) from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id));
    perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id order by x.line_id for update;
    perform 1 from public.purchase_line_costs k where k.company_id = p_company_id
       and k.line_id in (select x.line_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id) order by k.line_id for update;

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
              left join lateral (select y from jsonb_array_elements(case when jsonb_typeof(p -> 'weights') = 'array' then p -> 'weights' else '[]' end) y where (y ->> 'invoice_line_id')::uuid = l.id limit 1) w on true
             where x.company_id = p_company_id and x.invoice_id = v_inv.id) q;
    if jsonb_typeof(p -> 'weights') = 'array' and (select count(distinct y ->> 'invoice_line_id') < count(*) or bool_or(not exists (select 1 from jsonb_array_elements(v_lines) l where l ->> 'id' = lower(y ->> 'invoice_line_id')))
                                                      from jsonb_array_elements(p -> 'weights') y) then
      v_errors := v_errors || '{"field": "weights", "code": "invalid"}'::jsonb;
    elsif v_live and exists (select 1 from jsonb_array_elements(p -> 'sources') y where y ->> 'basis' = 'weight') then
      select v_errors || coalesce(jsonb_agg(jsonb_build_object('field', 'weights', 'code', 'weight_required', 'invoice_line_id', l -> 'id', 'item', l -> 'item') order by (l ->> 'n')::int), '[]'::jsonb) into v_errors
        from jsonb_array_elements(v_lines) l where (l ->> 'u')::numeric > 0 and l ->> 'weight' is null;
    end if;
    for v_s, v_i in select x.y, x.n from jsonb_array_elements(p -> 'sources') with ordinality x(y, n) order by x.n loop
      select l.id, l.debit, l.account_id, l.branch_id, x.id as entry_id, x.number, x.entry_date, x.status, x.source_type, a.code, a.import_basis, b.is_active, b.code as branch into v_l
        from public.journal_lines l join public.journal_entries x on x.company_id = l.company_id and x.id = l.entry_id join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
        join public.branches b on b.company_id = l.company_id and b.id = l.branch_id
       where l.company_id = p_company_id and l.id = (v_s ->> 'journal_line_id')::uuid and private.can_access_branch(p_company_id, l.branch_id);
      v_k := case when v_l.id is null then 'not_found' when exists (select 1 from jsonb_array_elements(v_src) y where (y ->> 'line')::uuid = v_l.id) then 'duplicate' when v_l.status <> 'posted' then 'not_posted'
                  when v_l.source_type not in ('manual', 'voucher') or v_l.debit = 0 or v_l.import_basis is null then 'not_import_account' when not v_l.is_active then 'branch_inactive' end;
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
                                                   from public.journal_lines l join public.journal_entries x on x.company_id = l.company_id and x.id = l.entry_id
                                                  where l.company_id = p_company_id and l.account_id = g.acc and l.branch_id = g.br and x.source_type <> 'year_close' group by l.entry_date) b where b.nx is null or b.nx > v_date)
                          + coalesce((select sum(s.amount_base) from private.expense_distribution_sources s join public.journal_lines l on l.company_id = s.company_id and l.id = s.journal_line_id
                                       where s.company_id = p_company_id and s.distribution_id = v_old.id and l.account_id = g.acc and l.branch_id = g.br), 0) as least
                from (select (y ->> 'acc')::uuid as acc, (y ->> 'br')::uuid as br, y ->> 'code' as code, min((y ->> 'n')::int) as n, sum((y ->> 'amount')::numeric) as taken from jsonb_array_elements(v_src) y group by 1, 2, 3) g) q
       where q.taken > q.least;
    end if;
    -- a closed day, last: the first open one from there to today, if there is one
    if v_errors = '[]' then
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
      v_back := private.expense_distribution_undo(p_company_id, v_old.id, btrim(p #>> '{replaces,reason}'), v_req, v_today);
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    v_at := clock_timestamp();
    v_total := (select sum((y ->> 'amount')::numeric) from jsonb_array_elements(v_src) y);
    if v_live then
      update public.purchase_line_receipts x set weight_kg = (y ->> 'weight_kg')::numeric, updated_at = now() from jsonb_array_elements(case when jsonb_typeof(p -> 'weights') = 'array' then p -> 'weights' else '[]' end) y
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
revoke execute on function public.expense_distribution_post(uuid, jsonb) from public, anon;
grant execute on function public.expense_distribution_post(uuid, jsonb) to authenticated;

-- ================================================================ public.expense_distribution_cancel
create function public.expense_distribution_cancel(p_company_id uuid, p_distribution_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(p_reason, E' \t\r\n\u00a0'), '');
  v_errors jsonb := '[]'::jsonb;
  v_d private.expense_distributions%rowtype;
  v_back jsonb;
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
  select * into v_d from private.expense_distributions d where d.company_id = p_company_id and d.id = p_distribution_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.invoice.post', v_d.branch_id);
  perform pg_advisory_xact_lock(hashtextextended('expense_distribution:' || p_company_id::text || ':' || p_request_id::text, 0));
  perform 1 from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_d.invoice_id for update;
  select * into v_d from private.expense_distributions d where d.company_id = p_company_id and d.id = p_distribution_id for update;
  if v_d.cancel_request_id = p_request_id and v_d.cancelled_by <> auth.uid() then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = '{"field": "request_id"}';
  elsif exists (select 1 from private.expense_distributions d where d.company_id = p_company_id and (d.client_request_id = p_request_id or d.cancel_request_id = p_request_id and (d.id <> v_d.id or d.cancel_reason <> v_reason))) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = '{"errors": [{"field": "request_id", "code": "conflict"}]}';
  elsif v_d.status = 'cancelled' and v_d.cancel_request_id <> p_request_id then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_d.status)::text;
  elsif v_d.status = 'posted' then
    perform private.lock_items((select array_agg(distinct x.item_id) from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_d.invoice_id));
    perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_d.invoice_id order by x.line_id for update;
    perform 1 from public.purchase_line_costs k where k.company_id = p_company_id
       and k.line_id in (select x.line_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_d.invoice_id) order by k.line_id for update;
    v_back := private.expense_distribution_undo(p_company_id, v_d.id, v_reason, p_request_id, (select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date from public.companies c where c.id = p_company_id));
    perform private.audit_event(p_company_id, 'expense_distribution_cancel', 'purchase_invoices', v_d.invoice_id, v_d.number, v_back);
  end if;
  return jsonb_build_object('id', v_d.id, 'number', v_d.number, 'status', 'cancelled', 'invoice_id', v_d.invoice_id) || case when v_back is null then '{"replayed": true}'::jsonb else '{}'::jsonb end;
end $$;
revoke execute on function public.expense_distribution_cancel(uuid, uuid, text, uuid) from public, anon;
grant execute on function public.expense_distribution_cancel(uuid, uuid, text, uuid) to authenticated;
