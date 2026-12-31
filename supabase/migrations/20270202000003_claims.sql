-- T013 file 3 of PR 3: a claim on a purchase received later: posted, settled (accepted or refused, in parts), its settlement cancelled, itself cancelled; and what it holds.
-- Nothing calls the four RPCs before the app is updated: safe alone.
-- Decisions:
--  A. Right: purchases.return.post and inventory.cost.view, at the invoice's branch. Only a posted invoice received later; only what is awaited of it.
--  B. purchase_claim_post takes the goods off 1144 to 1156 at the invoice's rate; in the invoice's currency they are worth private.purchase_currency_share, so claims, returns and
--     credits of one invoice never exceed it, and an acceptance is never refused. The extra costs of what is lost stay with the goods we keep, by ONE private.purchase_value_spread;
--     with nothing kept or awaited they are a loss (5113). The cents between currency and stock go to 5515, bounded; above the bound the entry is refused, but for a claim after a
--     price credit, whose difference goes to 5111 as a goods return's does (the credit is netted by gross value in the currency and by net value in stock).
--  C. A claim worth 0 is settled at once, without a settlement or a credit note, and has an entry only when something moves. outcome accepted | rejected settles it whole in the
--     same call, with the claim's own request id and hash; the replay is judged on the claim.
--  D. A settlement takes base, tax and freight by the part of what is open; the one that empties the claim takes all that is left. Its tax is shared line by line from what each
--     has left, and each tax account's pounds are cumulative, so the parts equal the whole on every account in both currencies. Accepted: Dr 2111 / Cr 1156, the tax accounts, and
--     a credit note (purchase_returns, claim_credit) in the PRT series. Refused: Dr 5113 / Cr 1156; the input tax stays as the invoice set it.
--  E. purchase_claim_settlement_cancel: the last one that stands, dated today; not while a refund uses its credit note. The claim is open again for that amount.
--  F. purchase_claim_cancel: not while a settlement stands, nor after a later claim, return or price credit; not when the goods could not be awaited again (warehouse or branch
--     stopped, base unit changed), nor while everything we have of an item is in our own truck and a part would come off it (own_transit). The entry is reversed, and what comes
--     back from elsewhere than where the claim put it is an entry of its own (purchase_claim_adjust).
--  G. Numbers: PRT, then the journal's row, then CLM, everywhere. A claim's number is in its entry's text, so the journal's row is locked and the number taken before the entry.
--  H. private.purchase_claim_settlement_issue has two callers: settle, and post with an outcome.
--  I. purchase_invoice_cancel: a claim that stands holds the invoice (lines / stale, reason has_claims, the latest, for only that one can be cancelled); returns and price credits
--     are asked first, accepted claims are no `has_returns`. branch_upsert: an open claim holds the branch.
-- Redefined, same signatures, security, settings and grants; what is added stands between the marks T13-3 (scripts/__tests__/t13-bodies.test.mjs).
set local lock_timeout = '5s';

-- ================================================================ private.purchase_claim_settlement_issue
-- One settlement of a claim whose row the caller holds (purchase_claim_settle, and purchase_claim_post with an outcome): its shares line by line from what is left, its entry,
-- its credit note, the claim's open figures. p_amount is judged by the caller; p_number is the credit note's (taken before the first entry of the call), null for a refusal.
create or replace function private.purchase_claim_settlement_issue(p_company uuid, p_claim uuid, p_outcome text, p_amount numeric, p_date date, p_ref text, p_request uuid, p_hash text, p_number text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_c public.purchase_claims%rowtype;
  v_inv_no text;
  v_last boolean;
  v_base numeric;
  v_tax numeric;
  v_freight numeric;
  v_shares jsonb;
  v_acc record;
  v_taxb numeric := 0;
  v_n int := 0;
  v_ap numeric;
  v_diff numeric;
  v_bound numeric;
  v_id uuid := gen_random_uuid();
  v_ret uuid;
  v_entry uuid;
  v_desc text;
  v_jl jsonb;
  v_uid uuid := auth.uid();
begin
  select * into strict v_c from public.purchase_claims c where c.company_id = p_company and c.id = p_claim;
  select i.number into v_inv_no from public.purchase_invoices i where i.company_id = p_company and i.id = v_c.invoice_id;
  v_last := p_amount = v_c.open_amount;               -- the settlement that empties the claim takes all that is left of every figure
  v_base := case when v_last then v_c.open_base else private.round_money(v_c.open_base * p_amount / v_c.open_amount) end;
  v_tax := case when v_last then v_c.open_tax else private.round_money(v_c.open_tax * p_amount / v_c.open_amount) end;
  v_freight := case when v_last then v_c.open_freight else private.round_money(v_c.open_freight * p_amount / v_c.open_amount) end;
  -- the lines: the tax by what each has left of its tax, the goods by what each has left of its net, largest remainder, then their order. Refusals count among what was taken
  select jsonb_agg(jsonb_build_object('claim_line_id', b.id, 'acc', b.acc, 'before', b.c0,
                                      'net', case when v_last then b.nl else round(b.fn + case when b.rn_n <= round((p_amount - v_freight - b.sfn) * 100) then 0.01 else 0 end, 2) end,
                                      'tax', case when v_last then b.tl else round(b.ft + case when b.rn_t <= round((v_tax - b.sft) * 100) then 0.01 else 0 end, 2) end, 'tax_base', 0) order by b.line_no)
    into v_shares
    from (select a.*, row_number() over (order by a.en - a.fn desc, a.line_no) as rn_n, sum(a.fn) over () as sfn, row_number() over (order by a.et - a.ft desc, a.line_no) as rn_t, sum(a.ft) over () as sft
            from (select q.*, x.en, x.et, floor(x.en * 100) / 100 as fn, floor(x.et * 100) / 100 as ft
                    from (select l.id, l.line_no, t.account_in as acc, l.net - coalesce(u.net, 0) as nl, l.tax_amount - coalesce(u.tax, 0) as tl, coalesce(u.tax, 0) as c0
                            from public.purchase_claim_lines l
                            join public.purchase_invoice_lines il on il.company_id = l.company_id and il.id = l.invoice_line_id
                            left join public.taxes t on t.company_id = il.company_id and t.id = il.tax_id
                            left join (select (y ->> 'claim_line_id')::uuid as id, sum((y ->> 'net')::numeric) as net, sum((y ->> 'tax')::numeric) as tax
                                         from public.purchase_claim_settlements s cross join lateral jsonb_array_elements(s.line_shares) y
                                        where s.company_id = p_company and s.claim_id = p_claim and s.status = 'posted' group by 1) u on u.id = l.id
                           where l.company_id = p_company and l.claim_id = p_claim) q
                   cross join lateral (select case when v_c.open_amount - v_c.open_freight > 0 then (p_amount - v_freight) * q.nl / (v_c.open_amount - v_c.open_freight) else 0 end as en,
                                              case when v_c.open_tax > 0 then v_tax * q.tl / v_c.open_tax else 0 end as et) x) a) b;

  if p_outcome = 'accepted' then
    v_ret := gen_random_uuid();
    v_desc := 'إشعار دائن ' || p_number || ' - مطالبة ' || v_c.number || ' - فاتورة ' || v_inv_no || coalesce(' - ' || p_ref, '');
    v_ap := private.round_money((p_amount + v_tax) * v_c.exchange_rate);
    v_jl := jsonb_build_array(
      jsonb_build_object('account_key', 'ap', 'debit', p_amount + v_tax, 'branch_id', v_c.branch_id, 'party_type', 'supplier', 'party_id', v_c.supplier_id, 'memo', v_desc, 'currency', v_c.currency)
        || case when v_c.currency = 'USD' then jsonb_build_object('exchange_rate', v_c.exchange_rate) else '{}'::jsonb end);
    if v_base > 0 then
      v_jl := v_jl || jsonb_build_object('account_id', v_c.claims_account_id, 'credit', v_base, 'currency', 'SDG', 'branch_id', v_c.branch_id, 'memo', v_desc);
    end if;
    -- each tax account in pounds: what its whole tax so far is worth, less what it was worth before, so that the parts add up to the tax of the claim at the invoice's rate
    for v_acc in select (y ->> 'acc')::uuid as acc, sum((y ->> 'before')::numeric) as c0, sum((y ->> 'tax')::numeric) as t from jsonb_array_elements(v_shares) y group by 1 having sum((y ->> 'tax')::numeric) > 0 order by 1 nulls last loop
      v_diff := private.round_money((v_acc.c0 + v_acc.t) * v_c.exchange_rate) - private.round_money(v_acc.c0 * v_c.exchange_rate);
      v_n := v_n + 1;
      continue when v_diff = 0;
      v_taxb := v_taxb + v_diff;
      v_jl := v_jl || (case when v_acc.acc is null then jsonb_build_object('account_key', 'tax_input') else jsonb_build_object('account_id', v_acc.acc) end
                       || jsonb_build_object('credit', v_diff, 'currency', 'SDG', 'branch_id', v_c.branch_id, 'memo', v_desc));
      select jsonb_agg(g.y || jsonb_build_object('tax_base', case when g.ex is null then (g.y ->> 'tax_base')::numeric else round(g.f + case when g.rn <= round((v_diff - g.sf) * 100) then 0.01 else 0 end, 2) end) order by g.n) into v_shares
        from (select h.*, row_number() over (order by h.ex - h.f desc nulls last, h.n) as rn, coalesce(sum(h.f) over (), 0) as sf
                from (select z.y, z.n, k.ex, floor(k.ex * 100) / 100 as f from jsonb_array_elements(v_shares) with ordinality z(y, n)
                       cross join lateral (select case when (z.y ->> 'acc')::uuid is not distinct from v_acc.acc then v_diff * (z.y ->> 'tax')::numeric / v_acc.t end as ex) k) h) g;
    end loop;
    v_diff := v_ap - v_base - v_taxb;
    v_bound := 0.02 + 0.01 * v_n;
    if abs(v_diff) > v_bound then
      raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY', detail = jsonb_build_object('debit', v_ap, 'credit', v_base + v_taxb, 'difference', v_diff, 'bound', v_bound)::text;
    elsif v_diff <> 0 then
      v_jl := v_jl || jsonb_build_object('account_key', 'rounding', case when v_diff > 0 then 'credit' else 'debit' end, abs(v_diff), 'currency', 'SDG', 'branch_id', v_c.branch_id, 'memo', v_desc);
    end if;
    v_entry := private.post_journal(p_company, v_c.branch_id, p_date, 'purchase_return', v_ret, v_desc, v_jl);
  else
    v_desc := 'مطالبة رفضها المورد ' || v_c.number || ' - فاتورة ' || v_inv_no || coalesce(' - ' || p_ref, '');
    v_entry := private.post_journal(p_company, v_c.branch_id, p_date, 'purchase_claim_loss', v_id, v_desc, jsonb_build_array(
      jsonb_build_object('account_key', 'inventory_loss', 'debit', v_base, 'currency', 'SDG', 'branch_id', v_c.branch_id, 'memo', v_desc),
      jsonb_build_object('account_id', v_c.claims_account_id, 'credit', v_base, 'currency', 'SDG', 'branch_id', v_c.branch_id, 'memo', v_desc)));
  end if;
  insert into public.purchase_claim_settlements (id, company_id, claim_id, line_no, outcome, settle_date, amount, freight_amount, tax_amount, amount_base, line_shares, supplier_ref, client_request_id, request_hash,
                                                 journal_entry_id, purchase_return_id, created_by)
  values (v_id, p_company, p_claim, (select coalesce(max(s.line_no), 0) + 1 from public.purchase_claim_settlements s where s.company_id = p_company and s.claim_id = p_claim), p_outcome, p_date, p_amount, v_freight,
          v_tax, v_base, (select jsonb_agg(z.y - 'acc' - 'before' order by z.n) from jsonb_array_elements(v_shares) with ordinality z(y, n)), p_ref, p_request, p_hash, v_entry, v_ret, v_uid);
  if v_ret is not null then
    insert into public.purchase_returns (id, company_id, branch_id, supplier_id, original_invoice_id, kind, number, return_date, currency, exchange_rate, supplier_ref, subtotal, discount_total, tax_total, total, total_base,
                                         inventory_amount, cogs_amount, request_id, request_hash, journal_entry_id, created_by, claim_settlement_id, freight_amount)
    values (v_ret, p_company, v_c.branch_id, v_c.supplier_id, v_c.invoice_id, 'claim_credit', p_number, p_date, v_c.currency, v_c.exchange_rate, p_ref, p_amount, 0, v_tax, p_amount + v_tax, v_ap,
            0, 0, p_request, p_hash, v_entry, v_uid, v_id, v_freight);
    insert into public.document_payments (company_id, branch_id, document_type, document_id, line_no, method, cash_account_id, currency, amount, rate, amount_base, created_by)
    values (p_company, v_c.branch_id, 'purchase_return', v_ret, 1, 'credit', null, v_c.currency, p_amount + v_tax, v_c.exchange_rate, v_ap, v_uid);
  end if;
  update public.purchase_claims c
     set open_amount = c.open_amount - p_amount, open_freight = c.open_freight - v_freight, open_tax = c.open_tax - v_tax, open_base = c.open_base - v_base,
         status = case when v_last then 'settled' else 'open' end, updated_at = now()
   where c.company_id = p_company and c.id = p_claim;
  perform private.audit_event(p_company, 'purchase_claim_settle', 'purchase_claims', p_claim, v_c.number,
    jsonb_build_object('invoice_id', v_c.invoice_id, 'invoice_number', v_inv_no, 'outcome', p_outcome, 'amount', p_amount, 'currency', v_c.currency, 'credit_note', p_number));
  return v_id;
end $$;
revoke execute on function private.purchase_claim_settlement_issue(uuid, uuid, text, numeric, date, text, uuid, text, text) from public, anon, authenticated;

-- ================================================================ public.purchase_claim_post
create or replace function public.purchase_claim_post(p_company_id uuid, p_claim jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_n0 int;
  v_req uuid;
  v_hash text;
  v_outcome text;
  v_ref text;
  v_notes text;
  v_c public.purchase_claims%rowtype;
  v_replay boolean := false;
  v_pre public.purchase_invoices%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_rate numeric;
  v_at timestamptz := now();
  v_today date;
  v_date date;
  v_ev record;
  v_line jsonb;
  v_i int := 0;
  v_seen text[] := '{}';
  v_over uuid[] := '{}';
  v_l record;
  v_unit uuid;
  v_factor numeric;
  v_qty numeric;
  v_base numeric;
  v_sum numeric;
  v_fx jsonb;
  v_rows jsonb := '[]'::jsonb;
  r record;
  v_kc public.purchase_line_costs%rowtype;
  v_g numeric;
  v_e numeric;
  v_o numeric;
  v_net numeric := 0;            -- the invoice's currency
  v_tax numeric := 0;
  v_goods numeric := 0;          -- SDG off 1144
  v_exp numeric := 0;
  v_room numeric;
  v_worth numeric;               -- SDG on 1156
  v_credited boolean;
  v_diff numeric;
  v_bound numeric;
  v_lost jsonb := '{}'::jsonb;   -- line -> the extra costs its lost units carried
  v_take jsonb;
  v_loss numeric := 0;
  v_sp jsonb := '{"transit": 0, "inventory": 0, "cogs": 0}';
  v_acc uuid;
  v_id uuid := gen_random_uuid();
  v_prt text;
  v_number text;
  v_memo text;
  v_jl jsonb := '[]'::jsonb;
  v_entry uuid;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  -- ---------------------------------------------------------------- shape
  if p_claim is null or jsonb_typeof(p_claim) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'claim', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_claim) k order by k collate "C" loop
    if v_k not in ('request_id', 'invoice_id', 'claim_date', 'notes', 'lines', 'outcome', 'supplier_ref') then      -- includes_expenses comes with imports, a later part of T013
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  foreach v_k in array array['request_id', 'invoice_id'] loop
    if coalesce(jsonb_typeof(p_claim -> v_k), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'required');
    elsif jsonb_typeof(p_claim -> v_k) <> 'string' or (p_claim ->> v_k) !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  foreach v_k in array array['notes', 'supplier_ref'] loop
    if coalesce(jsonb_typeof(p_claim -> v_k), 'null') not in ('null', 'string') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    elsif char_length(btrim(p_claim ->> v_k)) > (case v_k when 'notes' then 400 else 60 end) then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'too_long', 'max', case v_k when 'notes' then 400 else 60 end);
    end if;
  end loop;
  v_outcome := case when coalesce(jsonb_typeof(p_claim -> 'outcome'), 'null') = 'null' then 'open' else p_claim ->> 'outcome' end;
  if v_outcome not in ('open', 'accepted', 'rejected') then
    v_errors := v_errors || jsonb_build_object('field', 'outcome', 'code', 'invalid');
  elsif v_outcome = 'open' and jsonb_typeof(p_claim -> 'supplier_ref') = 'string' and btrim(p_claim ->> 'supplier_ref') <> '' then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_ref', 'code', 'not_allowed');       -- the reference is of his answer
  end if;
  if jsonb_typeof(p_claim -> 'lines') is distinct from 'array' or jsonb_array_length(p_claim -> 'lines') = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  elsif jsonb_array_length(p_claim -> 'lines') > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 200);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_req := (p_claim ->> 'request_id')::uuid;
  v_ref := nullif(btrim(p_claim ->> 'supplier_ref'), '');
  v_notes := nullif(btrim(p_claim ->> 'notes'), '');

  -- ---------------------------------------------------------------- the invoice's branch, then the replay of an earlier call of the same request
  select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = (p_claim ->> 'invoice_id')::uuid;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.return.post', v_pre.branch_id);
  perform private.authorize(p_company_id, 'inventory.cost.view', v_pre.branch_id);
  v_hash := md5((p_claim - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('purchase_claim_post:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'purchases.return.post', v_c.branch_id);
    if v_c.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_c.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
  elsif exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company_id and s.client_request_id = v_req)
        or exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.request_id = v_req) then       -- the id of another document
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the supplier when his account moves (an invoice's supplier never changes once posted), then the invoice
    if v_outcome = 'accepted' then
      perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
    end if;
    select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.id for update;
    if v_inv.branch_id is distinct from v_pre.branch_id then
      perform private.authorize(p_company_id, 'purchases.return.post', v_inv.branch_id);
      perform private.authorize(p_company_id, 'inventory.cost.view', v_inv.branch_id);
    end if;
    if v_inv.status <> 'posted' or v_inv.receipt_mode <> 'later' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(
        case when v_inv.status <> 'posted' then jsonb_build_object('field', 'invoice_id', 'code', 'not_posted', 'status', v_inv.status)
             else jsonb_build_object('field', 'invoice_id', 'code', 'not_later') end))::text;
    end if;
    v_rate := coalesce(v_inv.exchange_rate, 1);
    select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    v_date := v_today;
    if coalesce(jsonb_typeof(p_claim -> 'claim_date'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_claim -> 'claim_date') <> 'string' or (p_claim ->> 'claim_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
        v_date := (p_claim ->> 'claim_date')::date;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'invalid');
      end;
      -- the freight of what is lost goes onto goods that must be there already: not before the last receipt that stands
      select n.note_date, n.number into v_ev from public.receipt_notes n
       where n.company_id = p_company_id and n.invoice_id = v_inv.id and n.kind = 'later' and n.status = 'posted' order by n.note_date desc, n.number desc limit 1;
      if v_date > v_today then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'future');
      elsif v_date < v_inv.invoice_date then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'before_invoice', 'invoice_date', v_inv.invoice_date);
      elsif v_date < v_ev.note_date then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'before_receipt', 'note_date', v_ev.note_date, 'number', v_ev.number);
      end if;
    end if;

    -- -------------------------------------------------------------- the lines
    for v_line in select e from jsonb_array_elements(p_claim -> 'lines') e loop
      v_i := v_i + 1;
      v_n0 := jsonb_array_length(v_errors);
      if jsonb_typeof(v_line) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_line) k order by k collate "C" loop
        if v_k not in ('invoice_line_id', 'unit_id', 'qty', 'reason') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      if coalesce(v_line ->> 'reason', '') not in ('missing', 'damaged') then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'reason', 'code', 'invalid');
      end if;
      if jsonb_typeof(v_line -> 'invoice_line_id') is distinct from 'string' or (v_line ->> 'invoice_line_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'invalid');
        continue;
      end if;
      select x.*, l.unit_id, l.factor, it.base_unit_id into v_l
        from public.purchase_line_receipts x
        join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id
        join public.items it on it.company_id = x.company_id and it.id = x.item_id
       where x.company_id = p_company_id and x.invoice_id = v_inv.id and x.line_id = (v_line ->> 'invoice_line_id')::uuid;
      if not found then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'invoice_line_id', 'code', 'not_found');
        continue;
      end if;
      if coalesce(jsonb_typeof(v_line -> 'unit_id'), 'null') = 'null' then
        v_unit := v_l.unit_id;
      elsif jsonb_typeof(v_line -> 'unit_id') <> 'string' or (v_line ->> 'unit_id') !~* c_uuid then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'invalid');
        continue;
      else
        v_unit := (v_line ->> 'unit_id')::uuid;
      end if;
      if v_unit = v_l.unit_id then
        v_factor := v_l.factor;
      else
        select iu.factor into v_factor from public.item_units iu where iu.company_id = p_company_id and iu.item_id = v_l.item_id and iu.unit_id = v_unit;
        if not found then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'unit_id', 'code', 'not_found');
          continue;
        end if;
      end if;
      v_k := v_l.line_id::text || ':' || v_unit::text || ':' || coalesce(v_line ->> 'reason', '');
      if v_k = any (v_seen) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'lines', 'code', 'duplicate');
        continue;
      end if;
      v_seen := v_seen || v_k;
      v_txt := case when jsonb_typeof(v_line -> 'qty') in ('number', 'string') then v_line ->> 'qty' end;
      if v_txt is null or v_txt !~ '^[0-9]{1,14}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 or v_txt::numeric * v_factor <> round(v_txt::numeric * v_factor, 6) then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'invalid');
        continue;
      end if;
      v_qty := v_txt::numeric;
      v_base := v_qty * v_factor;
      v_fx := private.qty_fraction_check(p_company_id, v_l.item_id, v_unit, v_qty, v_factor);
      if v_fx is not null then
        v_errors := v_errors || (jsonb_build_object('line', v_i, 'field', 'qty') || v_fx);
      end if;
      -- never above what is awaited of the invoice line, all its entries together
      select v_base + coalesce(sum((x ->> 'base_qty')::numeric), 0) into v_sum from jsonb_array_elements(v_rows) x where (x ->> 'line_id')::uuid = v_l.line_id;
      if v_sum > v_l.open_qty and v_l.line_id <> all (v_over) then
        v_over := v_over || v_l.line_id;
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'qty', 'code', 'exceeds_remaining', 'ordered', trim_scale(round(v_l.ordered_qty / v_l.factor, 6)),
          'received', trim_scale(round(v_l.received_qty / v_l.factor, 6)), 'short', trim_scale(round(v_l.short_qty / v_l.factor, 6)), 'remaining', trim_scale(round(v_l.open_qty / v_l.factor, 6)));
      end if;
      if jsonb_array_length(v_errors) = v_n0 then
        v_rows := v_rows || jsonb_build_object('line_no', v_i, 'line_id', v_l.line_id, 'item_id', v_l.item_id, 'unit_id', v_unit, 'base_unit_id', v_l.base_unit_id, 'factor', v_factor, 'qty', v_qty,
                                               'base_qty', v_base, 'reason', v_line ->> 'reason');
      end if;
    end loop;

    -- -------------------------------------------------------------- the warehouses, ALL the invoice's items (the freight of what is lost goes onto the others), the orders, the lines
    perform 1 from public.warehouses w where w.company_id = p_company_id
       and w.id in (select x.warehouse_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id) order by w.id for key share;
    perform private.lock_items((select array_agg(distinct x.item_id) from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id));
    perform 1 from public.purchase_orders o
     where o.company_id = p_company_id
       and o.id in (select ol.order_id from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_inv.id)
     order by o.id for update;
    if v_date < v_today and not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' = 'claim_date') then
      select e.event_date, e.what into v_ev from private.purchase_last_value_event(p_company_id, (select array_agg(distinct (x ->> 'line_id')::uuid) from jsonb_array_elements(v_rows) x)) e
       order by e.event_date desc, e.what limit 1;
      if v_date < v_ev.event_date then
        v_errors := v_errors || jsonb_build_object('field', 'claim_date', 'code', 'before_cost_change', 'date', v_ev.event_date, 'what', v_ev.what);
      end if;
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id order by x.line_id for update;
    perform 1 from public.purchase_line_costs k where k.company_id = p_company_id
       and k.line_id in (select x.line_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_inv.id) order by k.line_id for update;
    perform private.assert_period_open(p_company_id, v_date);

    -- -------------------------------------------------------------- what the supplier is asked for, in the invoice's currency; never above what is left of the invoice
    v_rows := private.purchase_currency_share(p_company_id, v_inv.id, v_rows);
    select coalesce(sum((x ->> 'net')::numeric), 0), coalesce(sum((x ->> 'tax')::numeric), 0) into v_net, v_tax from jsonb_array_elements(v_rows) x;
    select exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id and x.kind = 'price_credit') into v_credited;
    v_room := v_inv.total - (select coalesce(sum(x.total), 0) from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_inv.id and x.kind in ('goods', 'price_credit'))
              - (select coalesce(sum(c.goods_amount + c.tax_amount), 0) from public.purchase_claims c where c.company_id = p_company_id and c.invoice_id = v_inv.id and c.status <> 'cancelled');
    if v_net + v_tax > v_room then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'total', 'code', 'exceeds_invoice', 'max', greatest(v_room, 0))))::text;
    end if;

    -- -------------------------------------------------------------- all the claimed units leave first, each entry with its share of 1144
    for r in select (x ->> 'line_no')::int as n, (x ->> 'line_id')::uuid as line_id, (x ->> 'base_qty')::numeric as base_qty from jsonb_array_elements(v_rows) x order by 1 loop
      select x.open_qty into v_o from public.purchase_line_receipts x where x.company_id = p_company_id and x.line_id = r.line_id;
      select * into v_kc from public.purchase_line_costs k where k.company_id = p_company_id and k.line_id = r.line_id;
      v_g := case when r.base_qty = v_o then v_kc.goods_transit else private.round_money(v_kc.goods_transit * r.base_qty / v_o) end;
      v_e := case when r.base_qty = v_o then v_kc.expense_transit else private.round_money(v_kc.expense_transit * r.base_qty / v_o) end;
      update public.purchase_line_receipts x set short_qty = x.short_qty + r.base_qty, updated_at = now() where x.company_id = p_company_id and x.line_id = r.line_id;
      update public.purchase_line_costs k set goods_total = k.goods_total - v_g, goods_transit = k.goods_transit - v_g, expense_total = k.expense_total - v_e, expense_transit = k.expense_transit - v_e,
             cost_version = k.cost_version + 1, updated_at = now() where k.company_id = p_company_id and k.line_id = r.line_id;
      v_goods := v_goods + v_g;
      v_exp := v_exp + v_e;
      v_lost := v_lost || jsonb_build_object(r.line_id::text, coalesce((v_lost ->> r.line_id::text)::numeric, 0) + v_e);
      v_rows := (select jsonb_agg(case when (y ->> 'line_no')::int = r.n then y || jsonb_build_object('g', v_g, 'e', v_e) else y end) from jsonb_array_elements(v_rows) y);
    end loop;
    -- their extra costs stay with the goods we keep: the line's own when some of it is kept or awaited; else the other lines by the value of what is live of them, by its
    -- quantity when only free goods are; else a loss. What each line takes is added up and spread by ONE call
    with live as (
      select x.line_id, l.line_no, x.ordered_qty, u.u, l.net * u.u / x.ordered_qty as val
        from public.purchase_line_receipts x join public.purchase_invoice_lines l on l.company_id = x.company_id and l.id = x.line_id
       cross join lateral (select x.open_qty + x.received_qty - (select coalesce(sum(b.base_qty), 0) from public.purchase_return_lines b where b.company_id = p_company_id and b.original_line_id = x.line_id) as u) u
       where x.company_id = p_company_id and x.invoice_id = v_inv.id),
    lost as (select q.k::uuid as line_id, q.v::numeric as e from jsonb_each_text(v_lost) q(k, v) where q.v::numeric > 0),
    w as (select v.line_id, v.line_no, case when sum(v.val) over () > 0 then v.val else v.u end as w from live v where v.u > 0),
    given as (
      select o.line_id as src, o.line_id, o.e as amount from lost o join live v on v.line_id = o.line_id where v.u > 0
      union all
      select a.src, a.line_id, a.f + case when a.rn <= round((a.e - a.sf) * 100) then 0.01 else 0 end
        from (select b.*, row_number() over (partition by b.src order by b.ex - b.f desc, b.line_no) as rn, sum(b.f) over (partition by b.src) as sf
                from (select o.line_id as src, o.e, w.line_id, w.line_no, o.e * w.w / sum(w.w) over (partition by o.line_id) as ex, floor(o.e * w.w / sum(w.w) over (partition by o.line_id) * 100) / 100 as f
                        from lost o join live v on v.line_id = o.line_id and v.u = 0 cross join w) b) a)
    select coalesce(jsonb_agg(jsonb_build_object('line_id', g.line_id, 'amount', g.amount)), '[]'::jsonb), v_exp - coalesce(sum(g.amount), 0) into v_take, v_loss
      from (select z.line_id, sum(z.amount) as amount from given z group by z.line_id having sum(z.amount) > 0) g;
    if jsonb_array_length(v_take) > 0 then
      v_sp := private.purchase_value_spread(p_company_id, v_inv.id, 'purchase_claim', v_id, v_take, 'expense', 1, v_date);
    end if;

    -- -------------------------------------------------------------- 1156, and the cents between the currency's share and the stock's
    v_worth := private.round_money(v_net * v_rate);
    v_diff := v_worth - v_goods;
    v_bound := ceil((jsonb_array_length(v_rows) * ((case when v_credited then 0.02 else 0.01 end) * v_rate + 0.02) + 0.02) * 100) / 100;
    if abs(v_diff) > v_bound and not v_credited then
      raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY', detail = jsonb_build_object('debit', v_worth, 'credit', v_goods, 'difference', v_diff, 'bound', v_bound)::text;
    end if;
    v_acc := private.mapped_account(p_company_id, v_inv.branch_id, 'supplier_claims');

    -- -------------------------------------------------------------- the numbers, one order everywhere: PRT (as purchase_return_post, before any entry), the journal's row, CLM last
    if v_outcome = 'accepted' and v_net > 0 then
      insert into public.document_sequences (company_id, branch_id, doc_type, prefix) values (p_company_id, v_inv.branch_id, 'purchase_return', 'PRT') on conflict (company_id, branch_id, doc_type) do nothing;
      v_prt := private.next_number(p_company_id, v_inv.branch_id, 'purchase_return');
    end if;
    if v_worth > 0 or v_diff <> 0 or v_loss > 0 or (v_sp ->> 'inventory')::numeric > 0 or (v_sp ->> 'cogs')::numeric > 0 then
      perform 1 from public.document_sequences s where s.company_id = p_company_id and s.branch_id = v_inv.branch_id and s.doc_type = 'journal' for update;
      v_number := private.next_number(p_company_id, v_inv.branch_id, 'clm');
      v_memo := 'مطالبة ' || v_number || ' - فاتورة ' || v_inv.number;
      select jsonb_agg(x.l || jsonb_build_object('currency', 'SDG', 'branch_id', v_inv.branch_id, 'memo', v_memo, case when x.dr > 0 then 'debit' else 'credit' end, abs(x.dr)) order by x.dr < 0, x.n) into v_jl
        from (values (1, jsonb_build_object('account_id', v_acc), v_worth), (2, jsonb_build_object('account_id', v_inv.transit_account_id), (v_sp ->> 'transit')::numeric),
                     (3, jsonb_build_object('account_key', 'inventory'), (v_sp ->> 'inventory')::numeric), (4, jsonb_build_object('account_key', 'cogs'), (v_sp ->> 'cogs')::numeric),
                     (5, jsonb_build_object('account_key', 'inventory_loss'), v_loss), (6, jsonb_build_object('account_id', v_inv.transit_account_id), - (v_goods + v_exp)),
                     (7, jsonb_build_object('account_key', case when abs(v_diff) > v_bound then 'cogs' else 'rounding' end), - v_diff)) x(n, l, dr) where x.dr <> 0;
      v_entry := private.post_journal(p_company_id, v_inv.branch_id, v_date, 'purchase_claim', v_id, v_memo, v_jl);
    else
      v_number := private.next_number(p_company_id, v_inv.branch_id, 'clm');
    end if;
    insert into public.purchase_claims (id, company_id, branch_id, invoice_id, supplier_id, number, claim_date, currency, exchange_rate, goods_amount, tax_amount, amount_base, open_amount, open_tax, open_base, status, notes,
                                        claims_account_id, client_request_id, request_hash, journal_entry_id, party_snapshot, created_at, created_by)
    values (v_id, p_company_id, v_inv.branch_id, v_inv.id, v_inv.supplier_id, v_number, v_date, v_inv.currency, v_rate, v_net, v_tax, v_worth, v_net, case when v_net > 0 then v_tax else 0 end,
            case when v_net > 0 then v_worth else 0 end, case when v_net > 0 then 'open' else 'settled' end, v_notes, v_acc, v_req, v_hash, v_entry,
            (select private.supplier_party_snapshot(s) from public.suppliers s where s.company_id = p_company_id and s.id = v_inv.supplier_id), clock_timestamp(), v_uid);
    insert into public.purchase_claim_lines (company_id, claim_id, line_no, invoice_line_id, item_id, unit_id, base_unit_id, qty, factor, base_qty, reason, goods_base, expense_base, net, tax_amount)
    select p_company_id, v_id, (x ->> 'line_no')::int, (x ->> 'line_id')::uuid, (x ->> 'item_id')::uuid, (x ->> 'unit_id')::uuid, (x ->> 'base_unit_id')::uuid, (x ->> 'qty')::numeric, (x ->> 'factor')::numeric,
           (x ->> 'base_qty')::numeric, x ->> 'reason', (x ->> 'g')::numeric, (x ->> 'e')::numeric, (x ->> 'net')::numeric, (x ->> 'tax')::numeric
      from jsonb_array_elements(v_rows) x;
    perform private.order_line_refresh(p_company_id, v_inv.id);
    perform private.purchase_receipt_refresh(p_company_id, v_inv.id);
    perform private.audit_event(p_company_id, 'purchase_claim_post', 'purchase_claims', v_id, v_number,
      jsonb_build_object('invoice_id', v_inv.id, 'invoice_number', v_inv.number, 'lines', jsonb_array_length(v_rows), 'amount', v_net, 'currency', v_inv.currency));
    if v_outcome <> 'open' and v_net > 0 then
      perform private.purchase_claim_settlement_issue(p_company_id, v_id, v_outcome, v_net, v_date, v_ref, v_req, v_hash, v_prt);
    end if;
    select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.id = v_id;
  end if;

  -- ---------------------------------------------------------------- the answer (the replay's too)
  return jsonb_build_object('id', v_c.id, 'number', v_c.number, 'status', v_c.status, 'branch_id', v_c.branch_id, 'invoice_id', v_c.invoice_id, 'claim_date', v_c.claim_date, 'currency', v_c.currency,
      'exchange_rate', v_c.exchange_rate, 'amount', v_c.goods_amount + v_c.freight_amount, 'freight_amount', v_c.freight_amount, 'tax_amount', v_c.tax_amount, 'amount_base', v_c.amount_base,
      'open_amount', v_c.open_amount, 'open_tax', v_c.open_tax, 'entry_id', v_c.journal_entry_id,
      'lines', (select jsonb_agg(jsonb_build_object('line_no', l.line_no, 'invoice_line_id', l.invoice_line_id, 'item_id', l.item_id, 'unit_id', l.unit_id, 'qty', trim_scale(l.qty), 'base_qty', trim_scale(l.base_qty),
                                                    'reason', l.reason, 'net', l.net, 'tax_amount', l.tax_amount) order by l.line_no)
                  from public.purchase_claim_lines l where l.company_id = p_company_id and l.claim_id = v_c.id),
      'split', (select jsonb_build_object('claimed', v_c.amount_base, 'to_transit', q.tr, 'to_inventory', q.iv, 'to_cogs', q.rc - q.iv,
                         'to_loss', (select sum(l.expense_base) from public.purchase_claim_lines l where l.company_id = p_company_id and l.claim_id = v_c.id) - q.tr - q.rc)
                  from (select coalesce(sum(s.transit_amount), 0) as tr, coalesce(sum(s.received_amount), 0) as rc,
                               coalesce((select sum(h.inventory_amount) from public.item_value_shifts h where h.company_id = p_company_id and h.source_type = 'purchase_claim' and h.source_id = v_c.id and not h.undo), 0) as iv
                          from public.purchase_cost_spreads s where s.company_id = p_company_id and s.source_type = 'purchase_claim' and s.source_id = v_c.id and not s.undo) q),
      'settlement', (select jsonb_build_object('id', s.id, 'line_no', s.line_no, 'outcome', s.outcome, 'status', s.status, 'amount', s.amount, 'purchase_return_id', s.purchase_return_id)
                       from public.purchase_claim_settlements s where s.company_id = p_company_id and s.claim_id = v_c.id and s.client_request_id = v_c.client_request_id),
      'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id),
      -- the order awaits the lost goods again until someone closes it
      'warnings', (select coalesce(jsonb_agg(jsonb_build_object('code', 'ORDER_STILL_OPEN', 'line', null, 'detail', jsonb_build_object('order_id', o.id, 'number', o.number)) order by o.number), '[]'::jsonb)
                     from public.purchase_orders o
                    where o.company_id = p_company_id and o.status in ('draft', 'sent', 'partly_received') and v_c.status <> 'cancelled'
                      and o.id in (select ol.order_id from public.purchase_claim_lines l join public.purchase_invoice_lines il on il.company_id = l.company_id and il.id = l.invoice_line_id
                                     join public.purchase_order_lines ol on ol.company_id = il.company_id and ol.id = il.order_line_id
                                    where l.company_id = p_company_id and l.claim_id = v_c.id and ol.qty > ol.received_qty + ol.in_transit_qty)))
    || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;

-- ================================================================ public.purchase_claim_settle
create or replace function public.purchase_claim_settle(p_company_id uuid, p_settle jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_txt text;
  v_req uuid;
  v_hash text;
  v_outcome text;
  v_ref text;
  v_amount numeric;
  v_pre public.purchase_claims%rowtype;
  v_c public.purchase_claims%rowtype;
  v_s public.purchase_claim_settlements%rowtype;
  v_replay boolean := false;
  v_today date;
  v_date date;
  v_prt text;
  v_id uuid;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  -- ---------------------------------------------------------------- shape
  if p_settle is null or jsonb_typeof(p_settle) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'settle', 'code', 'invalid')))::text;
  end if;
  for v_k in select k from jsonb_object_keys(p_settle) k order by k collate "C" loop
    if v_k not in ('request_id', 'claim_id', 'outcome', 'amount', 'settle_date', 'supplier_ref') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  foreach v_k in array array['request_id', 'claim_id'] loop
    if coalesce(jsonb_typeof(p_settle -> v_k), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'required');
    elsif jsonb_typeof(p_settle -> v_k) <> 'string' or (p_settle ->> v_k) !~* c_uuid then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'invalid');
    end if;
  end loop;
  v_outcome := p_settle ->> 'outcome';
  if v_outcome is null or v_outcome not in ('accepted', 'rejected') then
    v_errors := v_errors || jsonb_build_object('field', 'outcome', 'code', 'invalid');
  end if;
  if coalesce(jsonb_typeof(p_settle -> 'supplier_ref'), 'null') not in ('null', 'string') then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_ref', 'code', 'invalid');
  elsif char_length(btrim(p_settle ->> 'supplier_ref')) > 60 then
    v_errors := v_errors || jsonb_build_object('field', 'supplier_ref', 'code', 'too_long', 'max', 60);
  end if;
  if coalesce(jsonb_typeof(p_settle -> 'amount'), 'null') <> 'null' then
    v_txt := case when jsonb_typeof(p_settle -> 'amount') in ('number', 'string') then p_settle ->> 'amount' end;
    if v_txt is null or v_txt !~ '^[0-9]{1,16}(\.[0-9]{1,6})?$' or v_txt::numeric <= 0 or v_txt::numeric <> round(v_txt::numeric, 2) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
    else
      v_amount := v_txt::numeric;
    end if;
  end if;
  if coalesce(jsonb_typeof(p_settle -> 'settle_date'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_settle -> 'settle_date') <> 'string' or (p_settle ->> 'settle_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
      v_date := (p_settle ->> 'settle_date')::date;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'settle_date', 'code', 'invalid');
    end;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  v_req := (p_settle ->> 'request_id')::uuid;
  v_ref := nullif(btrim(p_settle ->> 'supplier_ref'), '');

  -- ---------------------------------------------------------------- the claim's branch, the replay
  select * into v_pre from public.purchase_claims c where c.company_id = p_company_id and c.id = (p_settle ->> 'claim_id')::uuid;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.return.post', v_pre.branch_id);
  perform private.authorize(p_company_id, 'inventory.cost.view', v_pre.branch_id);
  v_hash := md5((p_settle - 'request_id')::text);
  perform pg_advisory_xact_lock(hashtextextended('purchase_claim_settle:' || p_company_id::text || ':' || v_req::text, 0));
  select * into v_s from public.purchase_claim_settlements s where s.company_id = p_company_id and s.client_request_id = v_req;
  if found then
    if v_s.created_by is distinct from auth.uid() then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_s.request_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_replay := true;
    v_id := v_s.id;
    v_c := v_pre;
  elsif exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.request_id = v_req) then       -- the id of another document
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
  end if;

  if not v_replay then
    -- -------------------------------------------------------------- the supplier when he accepts (his account moves), the invoice, the claim
    if v_outcome = 'accepted' then
      perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
    end if;
    perform 1 from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.invoice_id for update;
    select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.id = v_pre.id for update;
    if v_c.status <> 'open' then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'claim_id', 'code', 'not_open', 'status', v_c.status)))::text;
    end if;
    v_amount := coalesce(v_amount, v_c.open_amount);
    if v_amount > v_c.open_amount then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'exceeds_open', 'open', v_c.open_amount);
    end if;
    select (now() at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    v_date := coalesce(v_date, v_today);
    if v_date > v_today then
      v_errors := v_errors || jsonb_build_object('field', 'settle_date', 'code', 'future');
    elsif v_date < v_c.claim_date then
      v_errors := v_errors || jsonb_build_object('field', 'settle_date', 'code', 'before_claim', 'claim_date', v_c.claim_date);
    end if;
/*DATE FLOOR>*/    -- (the accountant is asked; without the rule this block goes, and nothing else) an answer that was cancelled counted until the day of its cancel: another one dated before that
    -- day would count beside it, and 1156 would be below zero in between
    declare v_floor date; begin
      select max(s.cancel_date) into v_floor from public.purchase_claim_settlements s where s.company_id = p_company_id and s.claim_id = v_c.id and s.status = 'cancelled';
      if v_date < v_floor then
        v_errors := (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(v_errors) e where e ->> 'code' <> 'before_claim') || jsonb_build_object('field', 'settle_date', 'code', 'before_cancel', 'date', v_floor);
      end if;
    end;
/*<DATE FLOOR*/
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    perform private.assert_period_open(p_company_id, v_date);
    if v_outcome = 'accepted' then       -- before the first entry, as purchase_return_post
      insert into public.document_sequences (company_id, branch_id, doc_type, prefix) values (p_company_id, v_c.branch_id, 'purchase_return', 'PRT') on conflict (company_id, branch_id, doc_type) do nothing;
      v_prt := private.next_number(p_company_id, v_c.branch_id, 'purchase_return');
    end if;
    v_id := private.purchase_claim_settlement_issue(p_company_id, v_c.id, v_outcome, v_amount, v_date, v_ref, v_req, v_hash, v_prt);
    select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.id = v_c.id;
  end if;
  return (select jsonb_build_object('claim_id', v_c.id, 'number', v_c.number, 'status', v_c.status, 'amount', v_c.goods_amount + v_c.freight_amount, 'open_amount', v_c.open_amount, 'open_tax', v_c.open_tax,
                   'settlement', jsonb_build_object('id', s.id, 'line_no', s.line_no, 'outcome', s.outcome, 'status', s.status, 'amount', s.amount, 'purchase_return_id', s.purchase_return_id), 'warnings', '[]'::jsonb)
            from public.purchase_claim_settlements s where s.company_id = p_company_id and s.id = v_id)
         || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;

-- ================================================================ public.purchase_claim_cancel
create or replace function public.purchase_claim_cancel(p_company_id uuid, p_claim_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_errors jsonb := '[]'::jsonb;
  v_pre public.purchase_claims%rowtype;
  v_c public.purchase_claims%rowtype;
  v_inv public.purchase_invoices%rowtype;
  v_at timestamptz := now();
  v_today date;
  v_x record;
  r record;
  v_was record;                -- where the claim had put its extra costs
  v_now jsonb;                 -- from where they come back
  v_rev uuid;
  v_adj uuid;
  v_jl jsonb;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when v_reason is null then 'required' else 'too_long' end);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  select * into v_pre from public.purchase_claims c where c.company_id = p_company_id and c.id = p_claim_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, 'purchases.return.post', v_pre.branch_id);
  perform private.authorize(p_company_id, 'inventory.cost.view', v_pre.branch_id);
  perform pg_advisory_xact_lock(hashtextextended('purchase_claim_cancel:' || p_company_id::text || ':' || p_request_id::text, 0));
  select * into v_inv from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.invoice_id for update;
  select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.id = p_claim_id for update;
  -- one id cancels one thing: not another claim, nor a settlement, nor the same claim for another reason
  if exists (select 1 from public.purchase_claims c where c.company_id = p_company_id and c.cancel_request_id = p_request_id and c.id <> v_c.id)
     or exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company_id and s.cancel_request_id = p_request_id)
     or (v_c.cancel_request_id = p_request_id and v_c.cancelled_by is not distinct from auth.uid() and v_c.cancel_reason is distinct from v_reason) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
  end if;
  if v_c.status = 'cancelled' then
    if v_c.cancel_request_id = p_request_id and v_c.cancelled_by is not distinct from auth.uid() then
      return jsonb_build_object('id', v_c.id, 'number', v_c.number, 'status', v_c.status, 'invoice_id', v_c.invoice_id,
        'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id), 'warnings', '[]'::jsonb, 'replayed', true);
    elsif v_c.cancel_request_id = p_request_id then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_c.status)::text;
  end if;

  -- 1. his answer stands
  if exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company_id and s.claim_id = v_c.id and s.status = 'posted') then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'claim_settled')::text;
  end if;
  -- 2. a later document was reckoned on it: a claim, a return, a price credit. claims.created_at and journal_entries.posted_at are moments after the invoice's lock
  select q.number, q.type into v_x
    from (select c.number, 'claim'::text as type, c.created_at as at from public.purchase_claims c
           where c.company_id = p_company_id and c.invoice_id = v_c.invoice_id and c.status <> 'cancelled' and c.created_at > v_c.created_at
          union all
          select x.number, case x.kind when 'goods' then 'return' else 'price_credit' end, e.posted_at
            from public.purchase_returns x join public.journal_entries e on e.company_id = x.company_id and e.id = x.journal_entry_id
           where x.company_id = p_company_id and x.original_invoice_id = v_c.invoice_id and x.kind in ('goods', 'price_credit') and e.posted_at > v_c.created_at) q
   order by q.type = 'claim', q.at desc limit 1;      -- what cannot be cancelled is said first
  if found then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'later_event', 'number', v_x.number, 'type', v_x.type)::text;
  end if;
  -- 3. the goods would be awaited where nothing can come in, or in another unit
  perform 1 from public.warehouses w where w.company_id = p_company_id
     and w.id in (select x.warehouse_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id) order by w.id for key share;
  perform private.lock_items((select array_agg(distinct x.item_id) from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id));
  select w.id into v_x from public.purchase_claim_lines l join public.purchase_line_receipts x on x.company_id = l.company_id and x.line_id = l.invoice_line_id
    join public.warehouses w on w.company_id = x.company_id and w.id = x.warehouse_id
   where l.company_id = p_company_id and l.claim_id = v_c.id and not w.is_active order by l.line_no limit 1;
  if found then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'warehouse_inactive', 'warehouse_id', v_x.id)::text;
  end if;
  select l.item_id as id into v_x from public.purchase_claim_lines l join public.items it on it.company_id = l.company_id and it.id = l.item_id
   where l.company_id = p_company_id and l.claim_id = v_c.id and it.base_unit_id <> l.base_unit_id order by l.line_no limit 1;
  if found then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'item_changed', 'item_id', v_x.id)::text;
  end if;
  if exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = v_c.branch_id and not b.is_active) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'branch_inactive', 'branch_id', v_c.branch_id)::text;
  end if;
  perform 1 from public.purchase_orders o
   where o.company_id = p_company_id
     and o.id in (select ol.order_id from public.purchase_invoice_lines l join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                   where l.company_id = p_company_id and l.invoice_id = v_c.invoice_id)
   order by o.id for update;
  perform 1 from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id order by x.line_id for update;
  perform 1 from public.purchase_line_costs k where k.company_id = p_company_id
     and k.line_id in (select x.line_id from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id) order by k.line_id for update;
  select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
  perform private.assert_period_open(p_company_id, v_today);

  -- ---------------------------------------------------------------- the extra costs first, each part from where it is now; then the units and their own value
  select coalesce(sum(s.transit_amount), 0) as tr, coalesce(sum(s.cogs_amount), 0) as cg, coalesce(sum(s.received_amount - s.cogs_amount), 0) as iv into v_was
    from public.purchase_cost_spreads s where s.company_id = p_company_id and s.source_type = 'purchase_claim' and s.source_id = v_c.id and not s.undo;
  v_now := private.purchase_value_unspread(p_company_id, 'purchase_claim', v_c.id, v_today);
  for r in select l.invoice_line_id, sum(l.base_qty) as q, sum(l.goods_base) as g, sum(l.expense_base) as e from public.purchase_claim_lines l
            where l.company_id = p_company_id and l.claim_id = v_c.id group by l.invoice_line_id order by 1 loop
    update public.purchase_line_receipts x set short_qty = x.short_qty - r.q, updated_at = now() where x.company_id = p_company_id and x.line_id = r.invoice_line_id;
    update public.purchase_line_costs k set goods_total = k.goods_total + r.g, goods_transit = k.goods_transit + r.g, expense_total = k.expense_total + r.e, expense_transit = k.expense_transit + r.e,
           cost_version = k.cost_version + 1, updated_at = now() where k.company_id = p_company_id and k.line_id = r.invoice_line_id;
  end loop;
  if v_c.journal_entry_id is not null then
    v_rev := private.reverse_journal(p_company_id, v_c.journal_entry_id, v_today, v_reason);
  end if;
  select jsonb_agg(q.l || jsonb_build_object('currency', 'SDG', 'branch_id', v_c.branch_id, case when q.dr > 0 then 'debit' else 'credit' end, abs(q.dr)) order by q.dr < 0, q.n) into v_jl
    from (values (1, jsonb_build_object('account_id', v_inv.transit_account_id), v_was.tr - (v_now ->> 'transit')::numeric), (2, jsonb_build_object('account_key', 'inventory'), v_was.iv - (v_now ->> 'inventory')::numeric),
                 (3, jsonb_build_object('account_key', 'cogs'), v_was.cg - (v_now ->> 'cogs')::numeric)) q(n, l, dr) where q.dr <> 0;
  if v_jl is not null then
    v_adj := private.post_journal(p_company_id, v_c.branch_id, v_today, 'purchase_claim_adjust', v_c.id, 'فرق تكلفة إلغاء مطالبة ' || v_c.number, v_jl);
  end if;
  update public.purchase_claims c set status = 'cancelled', updated_at = now(), cancelled_at = v_at, cancelled_by = auth.uid(), cancel_date = v_today, cancel_reason = v_reason, cancel_request_id = p_request_id,
         reversal_entry_id = v_rev, adjust_entry_id = v_adj where c.company_id = p_company_id and c.id = v_c.id;
  perform private.order_line_refresh(p_company_id, v_c.invoice_id);
  perform private.purchase_receipt_refresh(p_company_id, v_c.invoice_id);
  perform private.audit_event(p_company_id, 'purchase_claim_cancel', 'purchase_claims', v_c.id, v_c.number, jsonb_build_object('reason', v_reason, 'invoice_id', v_c.invoice_id, 'invoice_number', v_inv.number));
  return jsonb_build_object('id', v_c.id, 'number', v_c.number, 'status', 'cancelled', 'invoice_id', v_c.invoice_id,
    'receipt_status', (select x.status from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_c.invoice_id), 'warnings', '[]'::jsonb);
end $$;

-- ================================================================ public.purchase_claim_settlement_cancel
create or replace function public.purchase_claim_settlement_cancel(p_company_id uuid, p_settlement_id uuid, p_reason text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_errors jsonb := '[]'::jsonb;
  v_ps public.purchase_claim_settlements%rowtype;
  v_pre public.purchase_claims%rowtype;
  v_s public.purchase_claim_settlements%rowtype;
  v_c public.purchase_claims%rowtype;
  v_at timestamptz := now();
  v_today date;
  v_last int;
  v_docs jsonb;
  v_rev uuid;
  v_replay boolean := false;
begin
  perform private.authorize(p_company_id, 'purchases.return.post');
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_request_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'required');
  end if;
  if v_reason is null or char_length(v_reason) > 400 then
    v_errors := v_errors || jsonb_build_object('field', 'reason', 'code', case when v_reason is null then 'required' else 'too_long' end);
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  select * into v_ps from public.purchase_claim_settlements s where s.company_id = p_company_id and s.id = p_settlement_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select * into v_pre from public.purchase_claims c where c.company_id = p_company_id and c.id = v_ps.claim_id;
  perform private.authorize(p_company_id, 'purchases.return.post', v_pre.branch_id);
  perform private.authorize(p_company_id, 'inventory.cost.view', v_pre.branch_id);
  perform pg_advisory_xact_lock(hashtextextended('purchase_claim_cancel:' || p_company_id::text || ':' || p_request_id::text, 0));
  if v_ps.outcome = 'accepted' then            -- an outcome never changes: his account moves, so he comes first
    perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
  end if;
  perform 1 from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_pre.invoice_id for update;
  select * into v_c from public.purchase_claims c where c.company_id = p_company_id and c.id = v_pre.id for update;
  select * into v_s from public.purchase_claim_settlements s where s.company_id = p_company_id and s.id = p_settlement_id for update;
  if exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company_id and s.cancel_request_id = p_request_id and s.id <> v_s.id)       -- as purchase_claim_cancel
     or exists (select 1 from public.purchase_claims c where c.company_id = p_company_id and c.cancel_request_id = p_request_id)
     or (v_s.cancel_request_id = p_request_id and v_s.cancelled_by is not distinct from auth.uid() and v_s.cancel_reason is distinct from v_reason) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
  end if;
  if v_s.status = 'cancelled' then
    if v_s.cancel_request_id is distinct from p_request_id then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_s.status)::text;
    elsif v_s.cancelled_by is distinct from auth.uid() then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    v_replay := true;
  else
    select max(s.line_no) into v_last from public.purchase_claim_settlements s where s.company_id = p_company_id and s.claim_id = v_c.id and s.status = 'posted';
    if v_s.line_no <> v_last then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'not_last', 'line_no', v_last)::text;
    end if;
    if v_s.purchase_return_id is not null then
      -- a cash refund of the credit note locks the supplier, then this row: with it held, none can pass beside this cancel
      perform 1 from public.purchase_returns x where x.company_id = p_company_id and x.id = v_s.purchase_return_id for update;
      select jsonb_agg(q.number order by q.number) into v_docs
        from (select distinct v.number from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
               where va.company_id = p_company_id and va.document_type = 'purchase_return' and va.document_id = v_s.purchase_return_id and v.status = 'posted') q;
      if v_docs is not null then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements', 'numbers', v_docs)::text;
      end if;
    end if;
    if exists (select 1 from public.branches b where b.company_id = p_company_id and b.id = v_c.branch_id and not b.is_active) then        -- it would leave an open claim in a stopped branch
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'branch_inactive', 'branch_id', v_c.branch_id)::text;
    end if;
    select (v_at at time zone coalesce(c.timezone, 'Africa/Khartoum'))::date into v_today from public.companies c where c.id = p_company_id;
    perform private.assert_period_open(p_company_id, v_today);

    v_rev := private.reverse_journal(p_company_id, v_s.journal_entry_id, v_today, v_reason);
    update public.purchase_claim_settlements s set status = 'cancelled', updated_at = now(), cancelled_at = v_at, cancelled_by = auth.uid(), cancel_date = v_today, cancel_reason = v_reason,
           cancel_request_id = p_request_id, reversal_entry_id = v_rev where s.company_id = p_company_id and s.id = v_s.id returning * into v_s;
    if v_s.purchase_return_id is not null then
      update public.purchase_returns x set status = 'cancelled', cancelled_at = v_at, cancelled_by = auth.uid(), cancel_reason = v_reason, cancel_request_id = p_request_id, reversal_entry_id = v_rev
       where x.company_id = p_company_id and x.id = v_s.purchase_return_id;
    end if;
    update public.purchase_claims c set open_amount = c.open_amount + v_s.amount, open_freight = c.open_freight + v_s.freight_amount, open_tax = c.open_tax + v_s.tax_amount, open_base = c.open_base + v_s.amount_base,
           status = 'open', updated_at = now() where c.company_id = p_company_id and c.id = v_c.id returning * into v_c;
    perform private.audit_event(p_company_id, 'purchase_claim_settlement_cancel', 'purchase_claims', v_c.id, v_c.number,
      jsonb_build_object('invoice_id', v_c.invoice_id, 'invoice_number', (select i.number from public.purchase_invoices i where i.company_id = p_company_id and i.id = v_c.invoice_id), 'outcome', v_s.outcome,
                         'amount', v_s.amount, 'currency', v_c.currency, 'reason', v_reason));
  end if;
  return jsonb_build_object('claim_id', v_c.id, 'number', v_c.number, 'status', v_c.status, 'amount', v_c.goods_amount + v_c.freight_amount, 'open_amount', v_c.open_amount, 'open_tax', v_c.open_tax,
           'settlement', jsonb_build_object('id', v_s.id, 'line_no', v_s.line_no, 'outcome', v_s.outcome, 'status', v_s.status, 'amount', v_s.amount, 'purchase_return_id', v_s.purchase_return_id), 'warnings', '[]'::jsonb)
         || case when v_replay then jsonb_build_object('replayed', true) else '{}'::jsonb end;
end $$;
do $$
declare
  f text;
begin
  foreach f in array array['public.purchase_claim_post(uuid, jsonb)', 'public.purchase_claim_settle(uuid, jsonb)', 'public.purchase_claim_cancel(uuid, uuid, text, uuid)', 'public.purchase_claim_settlement_cancel(uuid, uuid, text, uuid)'] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

-- ================================================================ public.purchase_invoice_cancel (latest earlier body: 20270131000004_later_purchase.sql)
create or replace function public.purchase_invoice_cancel(p_company_id uuid, p_invoice_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $mzpi_cancel$
declare
  v_uid uuid := auth.uid();
  v_perm text;
  v_pre public.purchase_invoices%rowtype;
  v_doc public.purchase_invoices%rowtype;
  v_reason text := nullif(regexp_replace(coalesce(p_reason, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  v_tz text;
  v_at timestamptz := now();
  v_today date;
  v_items uuid[];
  v_ret boolean := false;
  r record;
  v_rev uuid;
  v_was text;
/*T13-2>*/  v_grn jsonb;   -- the receipt notes of a later invoice that stand/*<T13-2*/
/*T13-3>*/  v_clm record;  -- the latest claim on it that stands/*<T13-3*/
begin
  v_perm := case when not private.has_permission(p_company_id, 'purchases.invoice.post') and private.has_permission(p_company_id, 'purchases.order.create')
                 then 'purchases.order.create' else 'purchases.invoice.post' end;
  perform private.authorize(p_company_id, v_perm);
  perform private.authorize(p_company_id, 'inventory.cost.view');
  if p_invoice_id is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select * into v_pre from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform private.authorize(p_company_id, case when v_pre.status = 'draft' then v_perm else 'purchases.invoice.post' end, v_pre.branch_id);
  if v_reason is not null and char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'too_long', 'max', 400)))::text;
  end if;

  -- T5-6 fix round 1 (I1): the supplier row BEFORE the invoice row, the order of supplier_payment_post (supplier -> the invoices it settles),
  -- so a cancel and a payment allocating to the invoice cannot deadlock. A posted invoice's supplier never changes (a draft's may: the lock
  -- below, on the locked row's supplier, stays as before and is a no-op when it is the same row)
  perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pre.supplier_id for no key update;
  select * into v_doc from public.purchase_invoices i where i.company_id = p_company_id and i.id = p_invoice_id for update;
  if v_doc.branch_id is distinct from v_pre.branch_id or v_doc.status is distinct from v_pre.status then
    perform private.authorize(p_company_id, case when v_doc.status = 'draft' then v_perm else 'purchases.invoice.post' end, v_doc.branch_id);
  end if;
  if v_doc.status = 'cancelled' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_doc.status)::text;
  end if;
  v_was := v_doc.status;

  if v_doc.status = 'draft' then
    -- a draft: the creator, or a member who holds purchases.invoice.post at its branch (DRAFT_NOT_OWN); no reason needed
    if v_doc.created_by is distinct from v_uid
       and not (private.has_permission(p_company_id, 'purchases.invoice.post') and private.can_access_branch(p_company_id, v_doc.branch_id)) then
      raise exception using errcode = 'P0001', message = 'DRAFT_NOT_OWN';
    end if;
  else
    if v_reason is null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'required')))::text;
    end if;
    perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_doc.supplier_id for no key update;
    select array_agg(distinct m.item_id) into v_items from public.stock_moves m
     where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id;
    perform private.lock_items(v_items);
    perform 1 from public.purchase_orders o
     where o.company_id = p_company_id
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id)
     order by o.id for update;
    -- 1. returns. final fix wave A4: a static query (purchase_returns exists since 20270120000005; the to_regclass + execute of 000004
    -- was for the time before it)
    select exists (select 1 from public.purchase_returns x where x.company_id = p_company_id and x.original_invoice_id = v_doc.id/*T13-3>*/ and x.kind in ('goods', 'price_credit')/*<T13-3*/) into v_ret;
    if v_ret then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_returns')::text;
    end if;
/*T13-3>*/    -- 1b. a claim: the latest is said, for only that one can be cancelled; `settled` = its settlement goes first
    select k.number, exists (select 1 from public.purchase_claim_settlements s where s.company_id = p_company_id and s.claim_id = k.id and s.status = 'posted') as settled into v_clm
      from public.purchase_claims k where k.company_id = p_company_id and k.invoice_id = v_doc.id and k.status <> 'cancelled' order by k.created_at desc limit 1;
    if v_clm.number is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_claims', 'number', v_clm.number, 'settled', v_clm.settled)))::text;
    end if;/*<T13-3*/
    -- 2. settlements (a posted voucher allocated to it)
    if exists (select 1 from public.voucher_allocations va join public.vouchers v on v.company_id = va.company_id and v.id = va.voucher_id
                where va.company_id = p_company_id and va.document_type = 'purchase_invoice' and va.document_id = v_doc.id and v.status = 'posted') then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'has_settlements')::text;
    end if;
/*T13-2>*/    -- 2b. received later: its goods come in and go back by their notes, and those go first
    select jsonb_agg(n.number order by n.number) into v_grn from public.receipt_notes n
     where v_doc.receipt_mode = 'later' and n.company_id = p_company_id and n.invoice_id = v_doc.id and n.kind = 'later' and n.status = 'posted';
    if v_grn is not null then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'lines', 'code', 'stale', 'reason', 'has_receipts', 'numbers', v_grn)))::text;
    end if;/*<T13-2*/
    -- 3. consumed (Review Focus 3): the goods are gone when the warehouse (batch) holds less than the invoice received there, or the company less
    --    than it received of the item; refused whatever allow_negative_stock says (read under the item locks)
    for r in select l.line_no, x.item_id, x.batch_id, x.q, x.bal
               /*T13-1 was "from (select m.item_id, m.batch_id, sum(m.qty) as q,"*/from (select m.warehouse_id, m.item_id, m.batch_id, sum(m.qty) as q,/*<T13-1*/ min(m.source_line_id::text)::uuid as line_id,
                            coalesce((select sb.qty from public.stock_balances sb /*T13-1 was "where sb.company_id = p_company_id and sb.warehouse_id = v_doc.warehouse_id
                                        and sb.item_id = m.item_id"*/where sb.company_id = p_company_id and sb.warehouse_id = m.warehouse_id
                                        and sb.item_id = m.item_id/*<T13-1*/ and sb.batch_id is not distinct from m.batch_id), 0) as bal
                       from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
/*T13-1 was "                      group by m.item_id, m.batch_id) x
"*/                      group by m.warehouse_id, m.item_id, m.batch_id) x
/*<T13-1*/               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.bal < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_strip_nulls(jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'batch_id', r.batch_id,
                                                        'received', trim_scale(r.q), 'available', trim_scale(greatest(r.bal, 0))))::text;
      end if;
    end loop;
    for r in select l.line_no, x.item_id, x.q,
                    coalesce((select sum(sb.qty) from public.stock_balances sb join public.warehouses w on w.company_id = sb.company_id and w.id = sb.warehouse_id
                               where sb.company_id = p_company_id and sb.item_id = x.item_id and w.kind <> 'transit'), 0)/*T12>*/ - (select coalesce(sum(sr.qty), 0) from public.stock_reserved sr where sr.company_id = p_company_id and sr.item_id = x.item_id)/*<T12*/ as cq
               from (select m.item_id, sum(m.qty) as q, min(m.source_line_id::text)::uuid as line_id from public.stock_moves m
                      where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
                      group by m.item_id) x
               join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.line_id
              order by l.line_no loop
      if r.cq < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'received', trim_scale(r.q),
                                      'available', trim_scale(greatest(r.cq, 0)))::text;
      end if;
    end loop;
/*T12>*/    --    and the goods of this warehouse that customers have bought and not taken yet are not there to go back
    for r in select min(l.line_no) as line_no, x.item_id, sum(x.qty) as q, /*T13-1 was "private.stock_available(p_company_id, v_doc.warehouse_id, x.item_id) as av"*/private.stock_available(p_company_id, x.warehouse_id, x.item_id) as av/*<T13-1*/
               from public.stock_moves x join public.purchase_invoice_lines l on l.company_id = p_company_id and l.id = x.source_line_id
              where x.company_id = p_company_id and x.source_type = 'purchase_invoice' and x.source_id = v_doc.id and x.move_type = 'purchase_receipt'
                and exists (select 1 from public.stock_reserved sr /*T13-1 was "where sr.warehouse_id = v_doc.warehouse_id and sr.item_id = x.item_id and sr.qty > 0)
              group by x.item_id order by 1 loop"*/where sr.warehouse_id = x.warehouse_id and sr.item_id = x.item_id and sr.qty > 0)
              group by x.warehouse_id, x.item_id order by 1 loop/*<T13-1*/
      if r.av < r.q then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('reason', 'consumed', 'line', r.line_no, 'item_id', r.item_id, 'received', trim_scale(r.q), 'available', trim_scale(greatest(r.av, 0)))::text;
      end if;
    end loop;/*<T12*/
    -- 4. the period of today
    select coalesce(c.timezone, 'Africa/Khartoum') into v_tz from public.companies c where c.id = p_company_id;
    v_today := (v_at at time zone v_tz)::date;
    perform private.assert_period_open(p_company_id, v_today);

    -- the goods back to the supplier, move for move, at EXACTLY the cost they came in at (decision J)
    /*T13-1 was "for r in select m.item_id, m.batch_id, m.source_line_id, m.qty, k.cost_amount"*/for r in select m.warehouse_id, m.item_id, m.batch_id, m.source_line_id, m.qty, k.cost_amount/*<T13-1*/
               from public.stock_moves m join public.stock_move_costs k on k.company_id = m.company_id and k.move_id = m.id
              where m.company_id = p_company_id and m.source_type = 'purchase_invoice' and m.source_id = v_doc.id and m.move_type = 'purchase_receipt'
              order by m.item_id, m.batch_id nulls first, m.created_at, m.id loop
      -- the receipt's own amount: the invoice entry is reversed below; when the item's value cannot carry it, the engine itself posts and records
      -- the shortfall (its cost difference on this move, decision J)
      perform /*T13-1 was "private.apply_stock_move(p_company_id, v_doc.branch_id, v_doc.warehouse_id, r.item_id, r.batch_id, - r.qty,"*/private.apply_stock_move(p_company_id, v_doc.branch_id, r.warehouse_id, r.item_id, r.batch_id, - r.qty,/*<T13-1*/ null,
                'purchase_return', 'purchase_invoice', v_doc.id, r.source_line_id, v_at, r.cost_amount);
    end loop;
    v_rev := private.reverse_journal(p_company_id, v_doc.journal_entry_id, v_today, v_reason);
/*T13-1>*/    -- its papers with it (an invoice posted before there were any has none)
    update public.receipt_notes n
       set status = 'reversed', reversed_at = v_at, reversed_by = v_uid, reverse_date = v_today, reverse_reason = v_reason, updated_at = now()
     where n.company_id = p_company_id and n.invoice_id = v_doc.id and n.kind = 'immediate' and n.status = 'posted';/*<T13-1*/

    -- the orders take back what this invoice received (decision H)
    update public.purchase_order_lines ol
       set received_qty = greatest(ol.received_qty - x.q, 0)
      from (select l.order_line_id, sum(round(l.base_qty / pl.factor, 6)) as q
              from public.purchase_invoice_lines l join public.purchase_order_lines pl on pl.company_id = l.company_id and pl.id = l.order_line_id
             where l.company_id = p_company_id and l.invoice_id = v_doc.id/*T13-2>*/ and v_doc.receipt_mode <> 'later'/*<T13-2*/ group by l.order_line_id) x
     where ol.company_id = p_company_id and ol.id = x.order_line_id;
    update public.purchase_orders o
       set status = case when not exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                       and ol.received_qty < ol.qty) then 'received'
                         when exists (select 1 from public.purchase_order_lines ol where ol.company_id = o.company_id and ol.order_id = o.id
                                                                                  and ol.received_qty > 0) then 'partly_received'
                         else 'sent' end,
           updated_at = now(), updated_by = v_uid
     where o.company_id = p_company_id and o.status in ('partly_received', 'received')
       and o.id in (select ol.order_id from public.purchase_invoice_lines l
                      join public.purchase_order_lines ol on ol.company_id = l.company_id and ol.id = l.order_line_id
                     where l.company_id = p_company_id and l.invoice_id = v_doc.id);
  end if;

  update public.purchase_invoices i
     set status = 'cancelled', cancel_reason = v_reason, cancelled_at = v_at, cancelled_by = v_uid, reversal_entry_id = v_rev, draft_payments = null,
         updated_at = now(), updated_by = v_uid
   where i.company_id = p_company_id and i.id = v_doc.id and i.status = v_doc.status
   returning * into v_doc;
  if not found then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'cancelled')::text;
  end if;
/*T13-2>*/  if v_was = 'posted' then
    -- nothing of it is awaited any more; and the order lines that a later invoice names, computed again
    delete from public.purchase_line_costs c using public.purchase_line_receipts x
     where x.company_id = p_company_id and x.invoice_id = v_doc.id and c.company_id = x.company_id and c.line_id = x.line_id;
    delete from public.purchase_line_receipts x where x.company_id = p_company_id and x.invoice_id = v_doc.id;
    delete from public.purchase_invoice_receipts x where x.company_id = p_company_id and x.invoice_id = v_doc.id;
    perform private.order_line_refresh(p_company_id, v_doc.id);
  end if;/*<T13-2*/
  perform private.audit_event(p_company_id, 'purchase_invoice_cancel', 'purchase_invoices', v_doc.id, v_doc.number,
    jsonb_build_object('reason', v_reason, 'was', v_was, 'reversal_entry_id', v_rev));
  return jsonb_build_object('id', v_doc.id, 'number', v_doc.number, 'status', v_doc.status, 'reversal_entry_id', v_doc.reversal_entry_id,
                            'cancelled_at', v_doc.cancelled_at);
end $mzpi_cancel$;

-- ================================================================ public.branch_upsert (latest earlier body: 20270131000004_later_purchase.sql)
create or replace function public.branch_upsert(p_company_id uuid, p_branch jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
/*rq>*/  v_rq jsonb;   -- the request id's claim/*<rq*/
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.branches%rowtype;
  v_code text;
  v_name_ar text;
  v_name_en text;
  v_address text;
/*T9-A>*/  v_city text;/*<T9-A*/
  v_phone text;
  v_active boolean;
  v_max int;
  v_disc numeric;              -- N5: settings.max_discount_pct
/*T13-2>*/  v_docs jsonb;                -- the purchases whose goods are still to come/*<T13-2*/
begin
  perform private.authorize(p_company_id, 'settings.manage');

  if p_branch is null or jsonb_typeof(p_branch) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'branch', 'code', 'invalid')))::text;
  end if;
/*rq>*/  v_rq := private.create_claim(p_company_id, 'branch_upsert', p_branch);
  if v_rq ? 'response' then return v_rq -> 'response'; end if;
  p_branch := p_branch - 'request_id';
/*<rq*/

  if p_branch ? 'id' then
    begin
      if jsonb_typeof(p_branch -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_branch ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;

  if v_id is not null then
    select * into v_cur from public.branches b where b.id = v_id and b.company_id = p_company_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- code
  if p_branch ? 'code' or v_id is null then
    if jsonb_typeof(p_branch -> 'code') = 'string'
       and (p_branch ->> 'code') ~ '^[A-Za-z0-9_-]{1,20}$' then
      v_code := p_branch ->> 'code';
    else
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  -- name_ar
  if p_branch ? 'name_ar' or v_id is null then
    if jsonb_typeof(p_branch -> 'name_ar') = 'string' then
      v_name_ar := btrim(p_branch ->> 'name_ar');
    end if;
    if v_name_ar is null or v_name_ar = '' or char_length(v_name_ar) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- optional text fields (json null clears)
  if p_branch ? 'name_en' then
    if jsonb_typeof(p_branch -> 'name_en') = 'string' and char_length(p_branch ->> 'name_en') <= 120 then
      v_name_en := nullif(btrim(p_branch ->> 'name_en'), '');
    elsif jsonb_typeof(p_branch -> 'name_en') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'name_en', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'address' then
    if jsonb_typeof(p_branch -> 'address') = 'string' and char_length(p_branch ->> 'address') <= 300 then
      v_address := nullif(btrim(p_branch ->> 'address'), '');
    elsif jsonb_typeof(p_branch -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
/*T9-A>*/  if p_branch ? 'city' then
    v_city := case when jsonb_typeof(p_branch -> 'city') = 'string' then nullif(private.trim_ws(p_branch ->> 'city'), '') end;
    if jsonb_typeof(p_branch -> 'city') not in ('string', 'null') or char_length(v_city) > 100 or v_city ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then
      v_errors := v_errors || jsonb_build_object('field', 'city', 'code', 'invalid');
    end if;
  end if;/*<T9-A*/
  if p_branch ? 'phone' then
    if jsonb_typeof(p_branch -> 'phone') = 'string' and char_length(p_branch ->> 'phone') <= 40 then
      v_phone := nullif(btrim(p_branch ->> 'phone'), '');
    elsif jsonb_typeof(p_branch -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_branch ? 'is_active' then
    if jsonb_typeof(p_branch -> 'is_active') = 'boolean' then
      v_active := (p_branch ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- N5: the branch discount limit (percent, 0..100, at most 2 decimals; json null removes it = 0, every discount needs approval)
  if p_branch ? 'max_discount_pct' and jsonb_typeof(p_branch -> 'max_discount_pct') <> 'null' then
    if jsonb_typeof(p_branch -> 'max_discount_pct') = 'number'
       and (p_branch ->> 'max_discount_pct')::numeric between 0 and 100
       and (p_branch ->> 'max_discount_pct')::numeric = round((p_branch ->> 'max_discount_pct')::numeric, 2) then
      v_disc := trim_scale((p_branch ->> 'max_discount_pct')::numeric);   -- review m-3: 5.0000000 is stored as 5 (the readers' pattern)
    else
      v_errors := v_errors || jsonb_build_object('field', 'max_discount_pct', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- serialise branch creation/activation per company so the limit cannot be raced.
  -- FOR NO KEY UPDATE (final review I7): create_cash_account below takes the per-company accounts advisory lock, while
  -- account_upsert holds that lock and then needs FOR KEY SHARE on this companies row (the accounts -> companies FK).
  -- FOR UPDATE would conflict with KEY SHARE and the two orders would deadlock; NO KEY UPDATE still serialises
  -- branch_upsert calls among themselves but lets the FK checks of account_upsert / create_cash_account through.
  select c.max_branches into v_max from public.companies c where c.id = p_company_id for no key update;

  if v_code is not null
     and exists (select 1 from public.branches b
                  where b.company_id = p_company_id and b.code = v_code and b.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE',
      detail = jsonb_build_object('field', 'code')::text;
  end if;

  if v_id is null then
    -- the branch's default sales warehouse reuses the code, and warehouse codes are company-unique
    if exists (select 1 from public.warehouses w where w.company_id = p_company_id and w.code = v_code) then
      raise exception using errcode = 'P0001', message = 'DUPLICATE',
        detail = jsonb_build_object('field', 'code')::text;
    end if;
    if coalesce(v_active, true)
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;

    v_id := gen_random_uuid();
    insert into public.branches (id, company_id, code, name_ar, name_en, address/*T9-A>*/, city/*<T9-A*/, phone, is_active, settings, created_by)
    values (v_id, p_company_id, v_code, v_name_ar, v_name_en, v_address/*T9-A>*/, v_city/*<T9-A*/, v_phone, coalesce(v_active, true),
            case when v_disc is not null then jsonb_build_object('max_discount_pct', v_disc) else '{}'::jsonb end, auth.uid());   -- N5
    insert into public.warehouses (company_id, branch_id, code, name_ar, name_en, kind, is_default_sales, created_by)
    values (p_company_id, v_id, v_code, v_name_ar, v_name_en, 'normal', true, auth.uid());

    -- T002 Task 5: a cash box per branch (a leaf under 111 with its own branch-level 'cash' mapping). Every company has
    -- a chart (onboarding, or the backfill 20261215000008 for older companies); a company without group 111 is a
    -- broken setup and the branch is refused (create_cash_account: VALIDATION_FAILED {field: chart, code: missing_group}).
    perform private.create_cash_account(p_company_id, v_id, 'cash', 'SDG', left('خزينة ' || v_name_ar, 120),
                                        left('Cash Box – ' || coalesce(v_name_en, v_name_ar), 120), true);
    -- end T002 Task 5
  else
    if v_active is true and not v_cur.is_active
       and (select count(*) from public.branches b where b.company_id = p_company_id and b.is_active) >= v_max then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'max_branches', 'code', 'limit')))::text;
    end if;
/*T13-2>*/    -- goods on their way to it could never be received: nothing is posted in a stopped branch
    if v_active is false and v_cur.is_active then
      v_docs := (select coalesce(jsonb_agg(d.number order by d.number), '[]'::jsonb) from (
        select distinct i.number from public.purchase_line_receipts x join public.purchase_invoices i on i.company_id = x.company_id and i.id = x.invoice_id
         where x.company_id = p_company_id and x.open_qty > 0 and x.branch_id = v_id order by i.number limit 20) d);
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'purchase_open', 'documents', v_docs)::text;
      end if;
    end if;/*<T13-2*/
/*T13-3>*/    -- nor one with a claim that is not settled: nothing could settle it there
    if v_active is false and v_cur.is_active then
      v_docs := (select coalesce(jsonb_agg(d.number order by d.number), '[]'::jsonb) from (
        select k.number from public.purchase_claims k where k.company_id = p_company_id and k.branch_id = v_id and k.status = 'open' order by k.number limit 20) d);
      if jsonb_array_length(v_docs) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE',
          detail = jsonb_build_object('field', 'is_active', 'reason', 'open_documents', 'kind', 'claim_open', 'documents', v_docs)::text;
      end if;
    end if;/*<T13-3*/
    update public.branches b
       set code = coalesce(v_code, b.code),
           name_ar = coalesce(v_name_ar, b.name_ar),
           name_en = case when p_branch ? 'name_en' then v_name_en else b.name_en end,
           address = case when p_branch ? 'address' then v_address else b.address end,
/*T9-A>*/           city = case when p_branch ? 'city' then v_city else b.city end,/*<T9-A*/
           phone = case when p_branch ? 'phone' then v_phone else b.phone end,
           is_active = coalesce(v_active, b.is_active),
           -- N5: only the key named; every other branch setting is kept
           settings = case when not (p_branch ? 'max_discount_pct') then b.settings
                           when v_disc is null then b.settings - 'max_discount_pct'
                           else b.settings || jsonb_build_object('max_discount_pct', v_disc) end,
           updated_at = now(), updated_by = auth.uid()
     where b.id = v_id and b.company_id = p_company_id;
  end if;

  return /*rq>*/private.create_keep(v_rq, /*<rq*/jsonb_build_object('id', v_id)/*rq>*/)/*<rq*/;
end $$;
