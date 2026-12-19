-- T006 M1 (missing fields plan): the KIND of a tax (نوع الضريبة), PRD 02 §7 and PRD 07 §7 «تقرير الضريبة».
-- A VAT return separates zero-rated supplies from exempt ones; both carry the rate 0, so the rate cannot tell them apart.
-- Adds taxes.kind and the two checks; redefines tax_upsert (the kind key, and the kind of a used tax is locked) and report_tax (the supplies
-- split). Nothing else changes:
-- no signature, no permission, no grant, no other function. The offline POS keeps working as before (it computes tax from the rate only and
-- pos_bootstrap is not changed: a zero-rated or exempt tax has rate 0, which it already handles).
-- Decisions:
--  A. taxes.kind text not null default 'standard', check kind in ('standard', 'zero', 'exempt') (taxes_kind_check) and
--     check kind = 'standard' or rate = 0 (taxes_kind_rate_check): a zero-rated or exempt tax never carries a rate. Every existing row
--     becomes 'standard' through the default (no row of another kind exists), so both checks hold for every existing row whatever its rate.
--  B. tax_upsert takes kind? in p_tax ('standard' | 'zero' | 'exempt'; anything else, a number or an empty string = {field:'kind',
--     code:'invalid'}). Create: absent or json null = 'standard'. Update: absent or json null = unchanged (the rule of every other key).
--     The pair is judged on the values the row will hold (what is sent, else what is stored); only when kind and rate are both valid:
--       * a non-standard kind with a rate other than 0, the rate sent (always on create) => {field:'rate', code:'kind_not_zero'};
--       * a kind changed to zero / exempt on a stored rate other than 0, no rate sent => {field:'kind', code:'rate_not_zero'}.
--     The table checks (A) are the database guarantee behind both.
--  C. report_tax adds `supplies` to its result; rows and totals are computed exactly as before, the R24 refusal (cost_restricted) is
--     unchanged and comes first:
--       supplies: {sales: {standard, zero, exempt}, purchases: {standard, zero, exempt} | null}
--     Each figure is the taxable value in SDG (the documents' net of discounts and of tax) of the lines that carry a tax of that kind, for
--     the window and the branches of the report (the document's branch = the branch of its entry lines), dated by the document's entries
--     like the ledger the rows are read from:
--       sales     = posted sales invoices (back office and POS) at their entry, minus each cancelled one at its cancellation entry, minus
--                   sales returns at their entry;
--       purchases = posted purchase invoices at their entry, minus each cancelled one at its cancellation entry, minus purchase returns at
--                   their entry (goods: the lines; a supplier credit note (price_credit): its subtotal under its own tax).
--     A document's figure per kind is round_money(sum of its lines' net x the document's exchange_rate) (1 for SDG).
--     The kind of a line is the kind of its tax (which no longer changes once a document names the tax, decision D), except that a line
--     whose frozen tax_rate is above 0 is always 'standard' (kept as a second guard: a taxed line is never reported as untaxed).
--     Lines without a tax are in none of the figures (they are outside the scope of the tax).
--     purchases is null for a caller without inventory.cost.view: the net of a stock purchase is its cost, and reading purchase documents
--     already needs that permission (owner decision q8, T005); the UI says why it is empty. Sales figures carry no cost.
--  D. (fix round 1) The kind of a tax that a document already names never changes, so the report of a past window never moves: report_tax
--     reads the kind from the tax at report time (lines freeze tax_rate, not the kind; a supplier credit note without tax freezes neither).
--     tax_upsert refuses a change of kind on such a tax with {field:'kind', code:'in_use'} (VALIDATION_FAILED, with the other field errors;
--     it replaces the rate/kind agreement errors, which would only repeat it). Sending the kind the tax already has, and every other key,
--     still passes; a tax no document names changes kind freely.
--     "Names" = a row of sales_invoice_lines, sales_return_lines, purchase_invoice_lines, purchase_return_lines, or purchase_returns.tax_id
--     (a supplier credit note) refers to the tax: the five places report_tax reads a kind from. Every status counts, drafts included: a draft
--     is posted later and is then reported with the tax's kind of that day, so a draft saved as zero-rated must stay zero-rated; a cancelled
--     document still counts in the window of its posting. The tax's foreign keys (on delete restrict) list two other referrers, which do
--     NOT count: sales_quote_lines (a quote is never in the report; its conversion writes invoice lines, which then count) and items.tax_id
--     (a default for new lines, not a document). The check runs after the tax row is locked (for update): a document line being written
--     at the same time holds a key-share lock on the row through its foreign key, so one of the two waits and the check sees the other.
--     The RATE of a used tax may still change, as before M1: every line freezes its tax_rate and tax_amount, so the past is unchanged; and the
--     one fallback to the tax's rate in report_tax (a credit note with tax_total 0) only decides standard against the tax's own kind, which
--     no longer changes, while a zero-rated or exempt tax keeps the rate 0 (decision A).
set local lock_timeout = '5s';

-- ================================================================ the column (decision A)
alter table public.taxes
  add column kind text not null default 'standard',
  add constraint taxes_kind_check check (kind in ('standard', 'zero', 'exempt')),
  add constraint taxes_kind_rate_check check (kind = 'standard' or rate = 0);

comment on column public.taxes.kind is
  'standard | zero (zero-rated) | exempt. zero and exempt carry rate 0 (taxes_kind_rate_check); report_tax splits supplies by it.';

-- ================================================================ tax_upsert (decision B)
-- Latest earlier body: 20261218000005 (T003 CC), plus the marked M1 additions. p_tax: {id?, name_ar, rate, is_inclusive?, account_out?,
-- account_in?, is_active?, kind?}. Signature, security definer, search_path, authorization, locks and grants are unchanged.
create or replace function public.tax_upsert(p_company_id uuid, p_tax jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_cur public.taxes%rowtype;
  v_name text;
  v_rate numeric;
  v_incl boolean;
  v_active boolean;
  v_kind text;   -- M1
  v_out uuid;
  v_in uuid;
  v_key text;
  v_type text;
  v_found boolean;
  v_box boolean;
  v_acc public.accounts%rowtype;
begin
  perform private.authorize(p_company_id, 'accounting.settings.manage');

  if p_tax is null or jsonb_typeof(p_tax) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'tax', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_tax -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_tax -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_tax ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select * into v_cur from public.taxes t where t.company_id = p_company_id and t.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
  end if;

  -- name_ar
  if v_id is null or coalesce(jsonb_typeof(p_tax -> 'name_ar'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'name_ar') = 'string' then
      v_name := btrim(p_tax ->> 'name_ar');
    end if;
    if v_name is null or v_name = '' or char_length(v_name) > 120 then
      v_errors := v_errors || jsonb_build_object('field', 'name_ar', 'code', 'invalid');
    end if;
  end if;
  -- rate: a JSON number, 0 <= rate <= 100, numeric(7,4)
  if v_id is null or coalesce(jsonb_typeof(p_tax -> 'rate'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'rate') = 'number' then
      v_rate := (p_tax ->> 'rate')::numeric;
    end if;
    if v_rate is null or v_rate < 0 or v_rate > 100 or v_rate <> round(v_rate, 4) then
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'invalid');
    end if;
  end if;
  -- flags
  if coalesce(jsonb_typeof(p_tax -> 'is_inclusive'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'is_inclusive') = 'boolean' then
      v_incl := (p_tax ->> 'is_inclusive')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_inclusive', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_tax -> 'is_active'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'is_active') = 'boolean' then
      v_active := (p_tax ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- kind (M1, decision B): 'standard' | 'zero' | 'exempt'; absent or json null = unchanged (create: 'standard')
  if coalesce(jsonb_typeof(p_tax -> 'kind'), 'null') <> 'null' then
    if jsonb_typeof(p_tax -> 'kind') = 'string' and (p_tax ->> 'kind') in ('standard', 'zero', 'exempt') then
      v_kind := p_tax ->> 'kind';
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'invalid');
    end if;
  end if;
  -- M1 fix round 1 (decision D): the kind of a tax that a document names does not change (the same kind sent again is no change)
  if v_kind is not null and v_id is not null and v_kind <> v_cur.kind
     and (exists (select 1 from public.sales_invoice_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.sales_return_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.purchase_invoice_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.purchase_return_lines l where l.company_id = p_company_id and l.tax_id = v_id)
          or exists (select 1 from public.purchase_returns r where r.company_id = p_company_id and r.tax_id = v_id)) then
    v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'in_use');
  end if;
  -- M1: a zero-rated or exempt tax carries the rate 0, judged on the values the row will hold, once kind and rate are each valid; the
  -- error names the rate when a rate was sent (always on create), else the kind that was changed
  if not exists (select 1 from jsonb_array_elements(v_errors) e where e ->> 'field' in ('rate', 'kind'))
     and coalesce(v_kind, v_cur.kind, 'standard') <> 'standard' and coalesce(v_rate, v_cur.rate) <> 0 then
    if v_rate is not null then
      v_errors := v_errors || jsonb_build_object('field', 'rate', 'code', 'kind_not_zero');
    else
      v_errors := v_errors || jsonb_build_object('field', 'kind', 'code', 'rate_not_zero');
    end if;
  end if;
  -- accounts: an active leaf account of this company
  foreach v_key in array array['account_out', 'account_in'] loop
    if coalesce(jsonb_typeof(p_tax -> v_key), 'null') = 'null' then
      continue;
    end if;
    begin
      if jsonb_typeof(p_tax -> v_key) <> 'string' then raise exception 'x'; end if;
      select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = (p_tax ->> v_key)::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'invalid');
      continue;
    end;
    v_found := found;
    v_type := 'asset';
    if v_key = 'account_out' then
      v_type := 'liability';
    end if;
    v_box := v_found and exists (select 1 from public.cash_accounts c
                                  where c.company_id = p_company_id and c.account_id = v_acc.id);
    if not v_found then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_found');
    elsif v_acc.is_group then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'group');
    elsif not v_acc.is_active then
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'inactive');
    elsif v_acc.currency <> 'SDG' or v_acc.type <> v_type or v_box or v_acc.is_control   -- CA
          or v_acc.is_cost_sensitive   -- CC (fix round 3): no cost account (the role would hide every document that carries the tax)
          or (v_acc.system_key is not null
              and v_acc.system_key <> case when v_key = 'account_out' then 'tax_output' else 'tax_input' end) then
      -- final review I3: no control account (AR 1131, AP 2111, inter-branch 1155, ...): of the system accounts only the
      -- default tax account of the same direction may be named
      v_errors := v_errors || jsonb_build_object('field', v_key, 'code', 'not_allowed');
    elsif v_key = 'account_out' then
      v_out := v_acc.id;
    else
      v_in := v_acc.id;
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    insert into public.taxes (company_id, name_ar, rate, is_inclusive, account_out, account_in, is_active, kind, created_by, updated_by)   -- M1: kind
    values (p_company_id, v_name, v_rate, coalesce(v_incl, false), v_out, v_in, coalesce(v_active, true), coalesce(v_kind, 'standard'),
            auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.taxes t
       set name_ar = coalesce(v_name, t.name_ar),
           rate = coalesce(v_rate, t.rate),
           is_inclusive = coalesce(v_incl, t.is_inclusive),
           account_out = case when p_tax ? 'account_out' then v_out else t.account_out end,
           account_in = case when p_tax ? 'account_in' then v_in else t.account_in end,
           is_active = coalesce(v_active, t.is_active),
           kind = coalesce(v_kind, t.kind),   -- M1
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = v_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;

-- ================================================================ report_tax (decision C)
-- Latest earlier body: 20261218000005 (T003 CC), plus the marked M1 additions: the result gains `supplies` (see decision C); rows, totals,
-- the R24 refusal, signature, security definer, search_path, statement_timeout, authorization and grants are unchanged.
create or replace function public.report_tax(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_a record;
  v_res jsonb;
  v_omit boolean;   -- CC
  v_sup jsonb;      -- M1
begin
  v_member := private.authorize(p_company_id, 'reports.profit.view', null, false);
  select * into v_a from private.report_args(p_company_id, v_member, p_filters, 'tax');

  with tx as (
    select a.id as account_id, 'output'::text as kind from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_output'
    union
    select m.account_id, 'output' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_output'
    union
    select t.account_out, 'output' from public.taxes t
     where t.company_id = p_company_id and t.account_out is not null
    union
    select a.id, 'input' from public.accounts a
     where a.company_id = p_company_id and a.system_key = 'tax_input'
    union
    select m.account_id, 'input' from public.account_mappings m
     where m.company_id = p_company_id and m.key = 'tax_input'
    union
    select t.account_in, 'input' from public.taxes t
     where t.company_id = p_company_id and t.account_in is not null),
  led as (
    select * from private.report_ledger(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to, false,
                                        array(select x.account_id from tx x), null, false, false)),
  r as (
    select x.kind, a.id, a.code, a.name_ar, a.name_en, coalesce(l.mov_dr, 0) as dr, coalesce(l.mov_cr, 0) as cr,
           case when x.kind = 'output' then coalesce(l.mov_cr, 0) - coalesce(l.mov_dr, 0)
                else coalesce(l.mov_dr, 0) - coalesce(l.mov_cr, 0) end as net
      from tx x
      join public.accounts a on a.company_id = p_company_id and a.id = x.account_id
      left join led l on l.a_id = x.account_id)
  select jsonb_build_object(
           'from', v_a.o_from, 'to', v_a.o_to,
           'rows', coalesce(jsonb_agg(jsonb_build_object(
               'account_id', r.id, 'code', r.code, 'name_ar', r.name_ar, 'name_en', r.name_en, 'kind', r.kind,
               'debit', r.dr, 'credit', r.cr, 'net', r.net) order by (r.kind = 'input'), r.code), '[]'::jsonb),
           'totals', jsonb_build_object(
               'output', coalesce(sum(r.net) filter (where r.kind = 'output'), 0),
               'input', coalesce(sum(r.net) filter (where r.kind = 'input'), 0),
               'net_payable', coalesce(sum(r.net) filter (where r.kind = 'output'), 0)
                              - coalesce(sum(r.net) filter (where r.kind = 'input'), 0)))
    into v_res from r;
  -- CC (R20 rule 5, ruling R24): the tax of a stock purchase is a fixed share of its cost, and a filing from a silently incomplete
  -- tax report is worse than none: when private.report_ledger would leave out a line of a restricted entry (the rows' accounts are
  -- the accounts it scans), the report is refused for a caller without inventory.cost.view.
  v_omit := private.report_scope_restricted(p_company_id, v_a.o_branches, v_a.o_from, v_a.o_to,
              array(select (x ->> 'account_id')::uuid from jsonb_array_elements(v_res -> 'rows') x), null, false);
  if v_omit then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  -- M1 (decision C): the taxable value of the window per side and tax kind, in SDG. ev = one row per document and entry that counts in the
  -- window (sgn +1 the posting entry, -1 a cancellation or a return), dated by its entry like the ledger the rows come from.
  with ev as (
    select 'sales'::text as side, 'si'::text as src, i.id as doc, i.exchange_rate as rate, x.sgn
      from public.sales_invoices i
      cross join lateral (values (i.journal_entry_id, 1), (i.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = i.company_id and e.id = x.eid
     where i.company_id = p_company_id and i.branch_id = any (v_a.o_branches) and i.status in ('posted', 'cancelled')
       and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'sales', 'sr', r.id, r.exchange_rate, -1
      from public.sales_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.journal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'purchases', 'pi', i.id, coalesce(i.exchange_rate, 1), x.sgn
      from public.purchase_invoices i
      cross join lateral (values (i.journal_entry_id, 1), (i.reversal_entry_id, -1)) x (eid, sgn)
      join public.journal_entries e on e.company_id = i.company_id and e.id = x.eid
     where i.company_id = p_company_id and i.branch_id = any (v_a.o_branches) and i.status in ('posted', 'cancelled')
       and e.entry_date between v_a.o_from and v_a.o_to
    union all
    select 'purchases', 'pr', r.id, r.exchange_rate, -1
      from public.purchase_returns r
      join public.journal_entries e on e.company_id = r.company_id and e.id = r.journal_entry_id
     where r.company_id = p_company_id and r.branch_id = any (v_a.o_branches) and e.entry_date between v_a.o_from and v_a.o_to),
  -- the taxed lines of those documents: (doc, src, net, frozen rate, tax); a credit note is one line, its subtotal under its own tax (it
  -- freezes no rate: a credit note that carried tax counts as taxed above 0, else the tax's rate today, which is 0 for every non-standard kind)
  ln as (
    select 'si'::text as src, l.invoice_id as doc, l.net, l.tax_rate, l.tax_id from public.sales_invoice_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.invoice_id in (select v.doc from ev v where v.src = 'si')
    union all
    select 'sr', l.return_id, l.net, l.tax_rate, l.tax_id from public.sales_return_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.return_id in (select v.doc from ev v where v.src = 'sr')
    union all
    select 'pi', l.invoice_id, l.net, l.tax_rate, l.tax_id from public.purchase_invoice_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.invoice_id in (select v.doc from ev v where v.src = 'pi')
    union all
    select 'pr', l.return_id, l.net, l.tax_rate, l.tax_id from public.purchase_return_lines l
     where l.company_id = p_company_id and l.tax_id is not null and l.return_id in (select v.doc from ev v where v.src = 'pr')
    union all
    select 'pr', r.id, r.subtotal, case when r.tax_total > 0 then 1 else t.rate end, r.tax_id
      from public.purchase_returns r join public.taxes t on t.company_id = r.company_id and t.id = r.tax_id
     where r.company_id = p_company_id and r.kind = 'price_credit' and r.id in (select v.doc from ev v where v.src = 'pr')),
  -- per document and kind: round_money(sum(net) x rate); a line taxed above 0 is always standard
  fig as (
    select v.side, case when l.tax_rate > 0 then 'standard' else t.kind end as kind,
           v.sgn * private.round_money(sum(l.net) * v.rate) as amt
      from ev v
      join ln l on l.src = v.src and l.doc = v.doc
      join public.taxes t on t.company_id = p_company_id and t.id = l.tax_id
     group by v.side, v.src, v.doc, v.sgn, v.rate, case when l.tax_rate > 0 then 'standard' else t.kind end)
  select jsonb_build_object(
           'sales', jsonb_build_object(
               'standard', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'standard'), 0),
               'zero', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'zero'), 0),
               'exempt', coalesce(sum(f.amt) filter (where f.side = 'sales' and f.kind = 'exempt'), 0)),
           'purchases', case when private.has_permission(p_company_id, 'inventory.cost.view') then jsonb_build_object(
               'standard', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'standard'), 0),
               'zero', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'zero'), 0),
               'exempt', coalesce(sum(f.amt) filter (where f.side = 'purchases' and f.kind = 'exempt'), 0)) end)
    into v_sup from fig f;
  return v_res || jsonb_build_object('supplies', v_sup);
end $$;

-- create or replace keeps the grants; stated again as every redefinition does
revoke execute on function public.tax_upsert(uuid, jsonb), public.report_tax(uuid, jsonb) from public, anon;
grant execute on function public.tax_upsert(uuid, jsonb), public.report_tax(uuid, jsonb) to authenticated;
