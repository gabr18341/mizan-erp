-- N5 item 5 (nav audit A-16, Tier 1 item 5): customer opening balances. T002 rule: the receivables control account takes no manual line and no
-- direct opening (20261218000002, CA); it is fed by the customers screen. This adds the server side of that screen, modelled on OPENING STOCK
-- (20261218000006): a document table, an apply RPC and an owner-only undo.
-- New: tables customer_openings and customer_opening_lines, RPCs customer_opening_set(p_company_id, p_opening) and
-- customer_opening_undo(p_company_id, p_opening_id, p_reason). Redefined (same signature, grants, security definer, search_path; change marked
-- "N5"): private.customer_open_items (latest body 20270112000004), so an opening line is due on its own due date.
-- Decisions:
--  A. Who: accounting.opening (owner, accountant, external_accountant by default; the T002 opening-balances right) at the opening's branch, and the
--     customer visible to the caller (the customers policy: all branches, or a restriction row on a branch he covers). Undo: the owner only (as
--     opening_stock_undo / opening_balances_undo), with accounting.opening.
--  B. Payload {request_id (REQUIRED uuid), customer_id, branch_id?, lines:[{amount, due_date?, reference?}]} (1..200 lines: per old invoice, or one
--     total). Unknown keys = {field:<key>, code:'unknown'} (a line's: {line, field, code:'unknown'}). amount: a JSON number > 0 in the CUSTOMER's
--     currency, at most 2 decimals in SDG and in USD (N6 ruling: to the cent, as invoices and receipts); the sum below 1e12. due_date: 'YYYY-MM-DD' within 3650 days of the opening
--     date (absent = the opening date + the customer's payment terms, decision E). A negative amount is a credit opening (an advance paid before
--     Mizan): not supported in this round (owner O40), {line, field:'amount', code:'credit_not_supported'}. reference: text 1..60 (an old invoice number). branch_id: required when the company
--     has more than one active branch (branch_id/required), else its only active branch; an active branch the customer is open to
--     (branch_id/not_found | inactive | customer_id/branch_not_allowed) and the caller covers (BRANCH_OUT_OF_SCOPE).
--     Customer: customer_id/required | invalid | not_found | cash_customer (it never owes) | inactive. One LIVE opening per customer:
--     customer_id/already_opened {opening_id} (correct it with undo, then set again).
--  C. Date = the OPENING DATE = the first day of the company's current fiscal year (company time zone), as opening stock and opening_balances_apply;
--     a closed period = PERIOD_CLOSED from the engine; no fiscal year = fiscal_year/no_fiscal_period.
--  D. The entry: ONE journal entry, source_type 'customer_opening' (not 'opening': the T002 opening tools count, refuse and undo only their own
--     source), source_id = the opening, dated the opening date, branch = the opening's branch: one debit line per payload line on the ar key of
--     the branch (party = the customer; journal line_no = the payload line_no, which customer_opening_lines keeps), and ONE credit line on
--     opening_balance (3214) for their sum in SDG. A USD customer's lines are in USD at the rate in force on the opening date
--     (private.sales_rate_at: none on that day = today's rate, the receipts' rule; no rate at all = exchange_rate/missing); the 3214 line is the
--     sum of the lines' rounded SDG amounts, so the entry balances to the cent.
--  E. Where it shows: the customer's statement and balance (journal lines with party = the customer), and private.customer_open_items (so
--     report_ar_aging, check_credit and the overdue rule): each line is a 'debit' item due on its due_date, else (owner O38) on the opening date +
--     the customer's payment_terms_days, like every non-invoice debit; null terms = no due date = never overdue (check_credit, and report_ar_aging
--     from 20270113000011). Receipts collect it: the automatic allocation pays the oldest debt first, openings included (owner O39,
--     20270113000011); the part taken by an opening stays on account and the open-items rule applies it to the opening. A USD customer's opening
--     is collected by a USD receipt (an SDG receipt of a USD customer settles USD invoices only, ruling S29: with no invoice to take it, it says
--     currency/usd_required_for_opening_balance).
--  F. Idempotency (the house request-id pattern): request_hash = md5 of the payload without request_id; an advisory lock per company
--     ('opening:<company>', the lock of every opening tool and of fiscal_year_close) comes first, then the replay lookup: the same request by the
--     same user with the same payload replays the stored result (replayed:true, nothing written); another user = DUPLICATE {field:'request_id'};
--     another payload = request_id/conflict. Then the customer row is locked FOR NO KEY UPDATE (as a receipt does).
--  G. Undo (owner): reason 1..400; under the same locks (opening lock, customer row, the opening row). Refused when already undone
--     (DOCUMENT_NOT_DRAFT {status}), when the fiscal year of the opening date is closed (period/year_closed, O12), and when ANY credit has touched
--     it: some line of the opening no longer owes its full amount in private.customer_open_items over the whole company
--     (opening_id/not_reversible {reason:'collected'}). The entry is reversed on the opening date (private.reverse_journal; PERIOD_CLOSED when that
--     period is closed, nothing written). The document stays as history (status 'undone'); a new opening may then be set.
--  H. Results. set: {id, status, customer_id, branch_id, entry_id, entry_date, currency, amount, exchange_rate, amount_base, lines:[{line_no, amount,
--     due_date, reference}]} (+ replayed:true). undo: {id, status:'undone', undo_entry_id}. Audit events customer_opening_set / customer_opening_undo,
--     and the row triggers.
--  I. Reads: both tables have RLS forced, a select policy (accounting.opening or sales.customers.view, and the opening's branch), no write grant.
set local lock_timeout = '5s';

-- ================================================================ customer_openings
create table public.customer_openings (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  customer_id       uuid not null,
  branch_id         uuid not null,
  status            text not null default 'posted' check (status in ('posted', 'undone')),
  entry_date        date not null,
  currency          text not null check (currency in ('SDG', 'USD')),
  amount            numeric(20, 4) not null check (amount > 0),              -- in the customer's currency
  exchange_rate     numeric(20, 8) not null check (exchange_rate > 0),
  amount_base       numeric(20, 4) not null check (amount_base > 0),         -- SDG, the 3214 line
  line_count        int not null check (line_count between 1 and 200),
  journal_entry_id  uuid not null,
  client_request_id uuid not null,
  request_hash      text not null check (request_hash ~ '^[0-9a-f]{32}$'),
  created_at        timestamptz not null default clock_timestamp(),
  created_by        uuid,
  undone_at         timestamptz,
  undone_by         uuid,
  undone_reason     text check (undone_reason is null or char_length(undone_reason) <= 400),
  undo_entry_id     uuid,
  unique (company_id, id),
  check ((status = 'undone') = (undone_at is not null)),
  check (status = 'undone' or (undone_by is null and undone_reason is null and undo_entry_id is null)),
  check (currency <> 'SDG' or exchange_rate = 1),
  foreign key (company_id, customer_id) references public.customers (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, undo_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create index customer_openings_customer_idx on public.customer_openings (company_id, customer_id);
create unique index customer_openings_live_uq on public.customer_openings (company_id, customer_id) where status = 'posted';
create index customer_openings_branch_idx on public.customer_openings (company_id, branch_id);
create index customer_openings_entry_idx on public.customer_openings (company_id, journal_entry_id);
create index customer_openings_undo_entry_idx on public.customer_openings (company_id, undo_entry_id);
create unique index customer_openings_request_uq on public.customer_openings (company_id, client_request_id);

create table public.customer_opening_lines (
  company_id uuid not null references public.companies (id) on delete restrict,
  opening_id uuid not null,
  line_no    int not null check (line_no between 1 and 200),                 -- = the journal line_no of its debit line
  amount     numeric(20, 4) not null check (amount > 0),
  due_date   date,                                                           -- null = the opening date + the customer's terms (O38)
  reference  text check (reference is null or (btrim(reference) <> '' and char_length(reference) <= 60)),
  primary key (company_id, opening_id, line_no),
  foreign key (company_id, opening_id) references public.customer_openings (company_id, id) on delete restrict
);

alter table public.customer_openings enable row level security;
alter table public.customer_openings force row level security;
alter table public.customer_opening_lines enable row level security;
alter table public.customer_opening_lines force row level security;
revoke all on public.customer_openings, public.customer_opening_lines from public, anon, authenticated;
grant select on public.customer_openings, public.customer_opening_lines to authenticated;
create policy customer_openings_select on public.customer_openings for select to authenticated
  using (((select private.has_permission(company_id, 'accounting.opening')) or (select private.has_permission(company_id, 'sales.customers.view')))
         and (select private.can_access_branch(company_id, branch_id)));
-- a line is read with its opening (the subquery runs under the policy above)
create policy customer_opening_lines_select on public.customer_opening_lines for select to authenticated
  using (exists (select 1 from public.customer_openings o where o.company_id = customer_opening_lines.company_id and o.id = customer_opening_lines.opening_id));
create trigger audit_customer_openings after insert or update or delete on public.customer_openings
  for each row execute function private.audit_trigger();
create trigger audit_customer_opening_lines after insert or update or delete on public.customer_opening_lines
  for each row execute function private.audit_trigger();

-- ================================================================ private.customer_open_items (latest earlier body: 20270112000004)
-- Same signature, result and rule; N5: a 'debit' item that is a line of a customer opening is due on that line's due_date when one was given
-- (decision E); else entry date + payment terms as every non-invoice debit (O38).
create or replace function private.customer_open_items(p_company uuid, p_customer uuid default null, p_branches uuid[] default null)
returns table (customer_id uuid, kind text, doc_id uuid, doc_date date, due_date date, branch_id uuid, amount numeric, owed numeric)
language plpgsql stable security definer set search_path = ''
as $fn$
begin
  -- Executed dynamically on purpose: the statement is planned with the ACTUAL arguments, so a call for one customer is driven by that customer's
  -- indexes (journal_lines_party_idx, sales_invoices_open_idx, voucher_allocations_document_idx) and a call for the company is one pass; a plan
  -- made for "p_customer is null or ..." could do neither. Per-customer totals are computed ONCE (group by) and joined, never as a subquery per customer.
  return query execute $q$
  with cust as (
    select c.id, c.currency, c.payment_terms_days
      from public.customers c
     where c.company_id = $1 $q$ || case when p_customer is null then '' else 'and c.id = $2' end || $q$),
  inv as (
    select i.customer_id as cid, i.id, i.branch_id, i.balance_due, i.invoice_date,
           coalesce(i.due_date, i.invoice_date + c.payment_terms_days) as due
      from public.sales_invoices i
      join cust c on c.id = i.customer_id
     where i.company_id = $1 and i.status = 'posted' and i.balance_due > 0
       and ($3 is null or i.branch_id = any ($3))),
  al as (
    select a.document_id, sum(a.amount) as amt
      from public.voucher_allocations a
      join public.vouchers v on v.company_id = a.company_id and v.id = a.voucher_id
     where a.company_id = $1 and a.document_type = 'sales_invoice' and v.status = 'posted'
       and ($3 is null or v.branch_id = any ($3))
       and a.document_id in (select x.id from inv x)
     group by a.document_id),
  led as (
    select l.id, l.party_id as cid, l.entry_date, l.branch_id,
           case when c.currency = 'SDG' then l.debit when l.currency = 'USD' and l.debit > 0 then l.amount_currency else 0 end as dr,
           case when c.currency = 'SDG' then l.credit when l.currency = 'USD' and l.credit > 0 then l.amount_currency else 0 end as cr_amt,
           -- N5: a customer opening line and its due date (a scalar lookup on the lines' primary key, evaluated for opening lines only, so the
           -- plan of the ledger scan is the one of 20270112000004)
           e.source_type = 'customer_opening' as op,
           case when e.source_type = 'customer_opening'
                then (select ol.due_date from public.customer_opening_lines ol
                       where ol.company_id = l.company_id and ol.opening_id = e.source_id and ol.line_no = l.line_no) end as op_due
      from public.journal_lines l
      join cust c on c.id = l.party_id
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where l.company_id = $1 and l.party_type = 'customer'
       and e.status = 'posted' and e.source_type not in ('reversal', 'sales_invoice')
       and ($3 is null or l.branch_id = any ($3))),
  itm as (
    select x.cid, 'invoice'::text as kind, x.id, x.invoice_date as dt, x.due, x.branch_id,
           greatest(x.balance_due - coalesce(al.amt, 0), 0) as amt
      from inv x left join al on al.document_id = x.id
    union all
    select y.cid, 'debit'::text, y.id, y.entry_date,
           coalesce(case when y.op then y.op_due end, y.entry_date + c.payment_terms_days),   -- N5: an opening line's own due date, else O38
           y.branch_id, y.dr
      from led y join cust c on c.id = y.cid
     where y.dr > 0),
  ledc as (select y.cid, sum(y.cr_amt) as cr from led y group by y.cid),
  alc as (select x.cid, sum(al.amt) as amt from al join inv x on x.id = al.document_id group by x.cid),
  cru as (
    select c.id as cid, greatest(coalesce(lc.cr, 0) - coalesce(ac.amt, 0), 0) as u
      from cust c left join ledc lc on lc.cid = c.id left join alc ac on ac.cid = c.id),
  ow as (
    select t.cid, t.kind, t.id, t.dt, t.due, t.branch_id, t.amt,
           greatest(t.amt - greatest(cru.u - coalesce(sum(t.amt) over (partition by t.cid order by t.due nulls last, t.dt, t.id
                                                                        rows between unbounded preceding and 1 preceding), 0), 0), 0) as owed
      from itm t join cru on cru.cid = t.cid
     where t.amt > 0),
  ab as (select o.cid, sum(o.amt - o.owed) as absorbed from ow o group by o.cid)
  select z.cid, z.kind, z.id, z.dt, z.due, z.branch_id, z.amt, z.owed
    from (select o.cid, o.kind, o.id, o.dt, o.due, o.branch_id, o.amt, o.owed from ow o
          union all
          select cru.cid, 'credit'::text, null::uuid, null::date, null::date, null::uuid, cru.u, cru.u - coalesce(ab.absorbed, 0)
            from cru left join ab on ab.cid = cru.cid
           where cru.u - coalesce(ab.absorbed, 0) > 0) z
   order by z.cid, (z.kind = 'credit'), z.due nulls last, z.dt, z.id
  $q$ using p_company, p_customer, p_branches;
end
$fn$;
revoke execute on function private.customer_open_items(uuid, uuid, uuid[]) from public, anon, authenticated;

-- ================================================================ private.customer_opening_result (decision H)
create or replace function private.customer_opening_result(p_company uuid, p_opening uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', o.id, 'status', o.status, 'customer_id', o.customer_id, 'branch_id', o.branch_id, 'entry_id', o.journal_entry_id,
           'entry_date', o.entry_date, 'currency', o.currency, 'amount', o.amount, 'exchange_rate', o.exchange_rate, 'amount_base', o.amount_base,
           'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'amount', l.amount, 'due_date', l.due_date, 'reference', l.reference)
                                               order by l.line_no), '[]'::jsonb)
                       from public.customer_opening_lines l where l.company_id = o.company_id and l.opening_id = o.id))
    from public.customer_openings o where o.company_id = p_company and o.id = p_opening
$$;
revoke execute on function private.customer_opening_result(uuid, uuid) from public, anon, authenticated;

-- ================================================================ customer_opening_set (decisions A-F, H)
create or replace function public.customer_opening_set(p_company_id uuid, p_opening jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_req uuid;
  v_hash text;
  v_prev public.customer_openings%rowtype;
  v_cust public.customers%rowtype;
  v_cust_id uuid;
  v_branch uuid;
  v_bactive boolean;
  v_nb int;
  v_tz text;
  v_fy uuid;
  v_date date;
  v_rate numeric := 1;
  v_l jsonb;
  v_i int := 0;
  v_amt numeric;
  v_due date;
  v_ref text;
  v_rows jsonb := '[]'::jsonb;
  v_sum numeric := 0;
  v_base numeric := 0;
  v_lines jsonb := '[]'::jsonb;
  v_id uuid := gen_random_uuid();
  v_entry uuid;
  v_live uuid;
begin
  perform private.authorize(p_company_id, 'accounting.opening');
  if p_opening is null or jsonb_typeof(p_opening) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'opening', 'code', 'invalid')))::text;
  end if;
  if coalesce(jsonb_typeof(p_opening -> 'request_id'), 'null') = 'null' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'required')))::text;
  elsif jsonb_typeof(p_opening -> 'request_id') <> 'string' or (p_opening ->> 'request_id') !~ c_uuid then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'invalid')))::text;
  end if;
  v_req := (p_opening ->> 'request_id')::uuid;
  v_hash := md5((p_opening - 'request_id')::text);

  -- ---------------------------------------------------------------- the opening lock, then the replay (decision F)
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));
  select * into v_prev from public.customer_openings o where o.company_id = p_company_id and o.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'accounting.opening', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash <> v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    return private.customer_opening_result(p_company_id, v_prev.id) || jsonb_build_object('replayed', true);
  end if;

  -- ---------------------------------------------------------------- shape
  for v_k in select k from jsonb_object_keys(p_opening) k loop
    if v_k not in ('request_id', 'customer_id', 'branch_id', 'lines') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;

  -- the customer (visible to the caller; locked like a receipt locks it)
  if coalesce(jsonb_typeof(p_opening -> 'customer_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'required');
  elsif jsonb_typeof(p_opening -> 'customer_id') <> 'string' or (p_opening ->> 'customer_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'invalid');
  else
    v_cust_id := (p_opening ->> 'customer_id')::uuid;
    select * into v_cust from public.customers c
     where c.company_id = p_company_id and c.id = v_cust_id
       and (c.all_branches or exists (select 1 from public.customer_branches cb
                                       where cb.company_id = c.company_id and cb.customer_id = c.id
                                         and private.can_access_branch(c.company_id, cb.branch_id)))
       for no key update;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'not_found');
      v_cust_id := null;
    elsif v_cust.is_cash_customer then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'cash_customer');
    elsif not v_cust.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'inactive');
    else
      select o.id into v_live from public.customer_openings o
       where o.company_id = p_company_id and o.customer_id = v_cust_id and o.status = 'posted';
      if v_live is not null then
        v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'already_opened', 'opening_id', v_live);
      end if;
    end if;
  end if;

  -- the branch
  if coalesce(jsonb_typeof(p_opening -> 'branch_id'), 'null') = 'null' then
    select count(*)::int, (array_agg(b.id))[1] into v_nb, v_branch from public.branches b where b.company_id = p_company_id and b.is_active;
    if v_nb <> 1 then
      v_branch := null;
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'required');
    end if;
  elsif jsonb_typeof(p_opening -> 'branch_id') <> 'string' or (p_opening ->> 'branch_id') !~ c_uuid then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
  else
    v_branch := (p_opening ->> 'branch_id')::uuid;
    select b.is_active into v_bactive from public.branches b where b.company_id = p_company_id and b.id = v_branch;
    if v_bactive is null then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
      v_branch := null;
    elsif not v_bactive then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive');
    end if;
  end if;
  if v_branch is not null then
    perform private.authorize(p_company_id, 'accounting.opening', v_branch);
    if v_cust_id is not null and not v_cust.all_branches
       and not exists (select 1 from public.customer_branches cb
                        where cb.company_id = p_company_id and cb.customer_id = v_cust_id and cb.branch_id = v_branch) then
      v_errors := v_errors || jsonb_build_object('field', 'customer_id', 'code', 'branch_not_allowed');
    end if;
  end if;

  -- the date (decision C), needed by the due dates
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_fy := private.ensure_fiscal_year(p_company_id, (now() at time zone v_tz)::date);
  if v_fy is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period')))::text;
  end if;
  select f.start_date into v_date from public.fiscal_years f where f.company_id = p_company_id and f.id = v_fy;

  -- the lines
  if jsonb_typeof(p_opening -> 'lines') is distinct from 'array' or jsonb_array_length(p_opening -> 'lines') = 0 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', case when p_opening ? 'lines' then 'invalid' else 'required' end);
  elsif jsonb_array_length(p_opening -> 'lines') > 200 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_many', 'max', 200);
  else
    for v_l in select e from jsonb_array_elements(p_opening -> 'lines') e loop
      v_i := v_i + 1;
      v_amt := null; v_due := null; v_ref := null;
      if jsonb_typeof(v_l) <> 'object' then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'line', 'code', 'invalid');
        continue;
      end if;
      for v_k in select k from jsonb_object_keys(v_l) k loop
        if v_k not in ('amount', 'due_date', 'reference') then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', v_k, 'code', 'unknown');
        end if;
      end loop;
      if jsonb_typeof(v_l -> 'amount') = 'number' and (v_l ->> 'amount')::numeric < 0 then
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'amount', 'code', 'credit_not_supported');   -- O40
      elsif jsonb_typeof(v_l -> 'amount') = 'number' and (v_l ->> 'amount')::numeric > 0 and (v_l ->> 'amount')::numeric < 1000000000000
         and (v_l ->> 'amount')::numeric = round((v_l ->> 'amount')::numeric, 2) then   -- N6 ruling: to the cent in SDG and USD
        v_amt := (v_l ->> 'amount')::numeric;
        v_sum := v_sum + v_amt;
      else
        v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'amount', 'code', case when v_l ? 'amount' then 'invalid' else 'required' end);
      end if;
      if coalesce(jsonb_typeof(v_l -> 'due_date'), 'null') <> 'null' then
        begin
          if jsonb_typeof(v_l -> 'due_date') <> 'string' or (v_l ->> 'due_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'x'; end if;
          v_due := (v_l ->> 'due_date')::date;
          if v_due not between v_date - 3650 and v_date + 3650 then raise exception 'x'; end if;
        exception when others then
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'due_date', 'code', 'invalid');
          v_due := null;
        end;
      end if;
      if coalesce(jsonb_typeof(v_l -> 'reference'), 'null') <> 'null' then
        if jsonb_typeof(v_l -> 'reference') = 'string' and btrim(v_l ->> 'reference') <> '' and char_length(btrim(v_l ->> 'reference')) <= 60 then
          v_ref := btrim(v_l ->> 'reference');
        else
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'reference', 'code', 'invalid');
        end if;
      end if;
      v_rows := v_rows || jsonb_build_array(jsonb_build_object('line_no', v_i, 'amount', v_amt, 'due_date', v_due, 'reference', v_ref));
    end loop;
    if v_sum >= 1000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'too_large');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the rate (decision D), then the entry
  if v_cust.currency = 'USD' then
    v_rate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
  end if;
  for v_l in select e from jsonb_array_elements(v_rows) e order by (e ->> 'line_no')::int loop
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object('account_key', 'ar', 'branch_id', v_branch, 'debit', (v_l ->> 'amount')::numeric, 'currency', v_cust.currency,
                         'exchange_rate', v_rate, 'party_type', 'customer', 'party_id', v_cust_id,
                         'memo', left('رصيد افتتاحي' || coalesce(' - ' || (v_l ->> 'reference'), ''), 500)));
    v_base := v_base + private.round_money((v_l ->> 'amount')::numeric * v_rate);
  end loop;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_key', 'opening_balance', 'branch_id', v_branch, 'credit', v_base,
                                                             'currency', 'SDG', 'memo', 'رصيد افتتاحي للعميل ' || v_cust.code));
  v_entry := private.post_journal(p_company_id, v_branch, v_date, 'customer_opening', v_id, left('رصيد افتتاحي للعميل ' || v_cust.name, 500), v_lines);

  insert into public.customer_openings (id, company_id, customer_id, branch_id, entry_date, currency, amount, exchange_rate, amount_base, line_count,
                                        journal_entry_id, client_request_id, request_hash, created_by)
  values (v_id, p_company_id, v_cust_id, v_branch, v_date, v_cust.currency, v_sum, v_rate, v_base, v_i, v_entry, v_req, v_hash, v_uid);
  insert into public.customer_opening_lines (company_id, opening_id, line_no, amount, due_date, reference)
  select p_company_id, v_id, (e ->> 'line_no')::int, (e ->> 'amount')::numeric, (e ->> 'due_date')::date, e ->> 'reference'
    from jsonb_array_elements(v_rows) e;
  perform private.audit_event(p_company_id, 'customer_opening_set', 'customer_openings', v_id, null,
    jsonb_build_object('customer_id', v_cust_id, 'branch_id', v_branch, 'currency', v_cust.currency, 'amount', v_sum, 'exchange_rate', v_rate,
                       'lines', v_i, 'entry_id', v_entry, 'entry_date', v_date));
  return private.customer_opening_result(p_company_id, v_id);
end $$;
revoke execute on function public.customer_opening_set(uuid, jsonb) from public, anon;
grant execute on function public.customer_opening_set(uuid, jsonb) to authenticated;

-- ================================================================ customer_opening_undo (decision G)
create or replace function public.customer_opening_undo(p_company_id uuid, p_opening_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_reason text;
  v_o public.customer_openings%rowtype;
  v_cust uuid;
  v_entry uuid;
begin
  v_member := private.authorize(p_company_id, 'accounting.opening');
  if not exists (select 1 from public.company_members m where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION', detail = jsonb_build_object('permission', 'owner')::text;
  end if;
  v_reason := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;
  if p_opening_id is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'opening_id', 'code', 'invalid')))::text;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));
  select o.customer_id into v_cust from public.customer_openings o where o.company_id = p_company_id and o.id = p_opening_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform 1 from public.customers c where c.company_id = p_company_id and c.id = v_cust for no key update;   -- receipts of the customer queue
  select * into v_o from public.customer_openings o where o.company_id = p_company_id and o.id = p_opening_id for update;
  perform private.authorize(p_company_id, 'accounting.opening', v_o.branch_id);
  if v_o.status <> 'posted' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_o.status)::text;
  end if;
  -- O12: a closed fiscal year is final (fiscal_year_close takes the same opening lock)
  if exists (select 1 from public.fiscal_years f
              where f.company_id = p_company_id and f.status = 'closed' and v_o.entry_date between f.start_date and f.end_date) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'period', 'code', 'year_closed')))::text;
  end if;
  -- untouched only: every debit line of the opening still owes its whole amount over the whole company (no credit was applied to it)
  if exists (select 1 from public.journal_lines l
               left join private.customer_open_items(p_company_id, v_cust) x on x.kind = 'debit' and x.doc_id = l.id
              where l.company_id = p_company_id and l.entry_id = v_o.journal_entry_id and l.party_type = 'customer' and l.debit > 0
                and (x.doc_id is null or x.owed <> x.amount)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'collected')))::text;
  end if;

  v_entry := private.reverse_journal(p_company_id, v_o.journal_entry_id, v_o.entry_date, v_reason);
  update public.customer_openings o
     set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason, undo_entry_id = v_entry
   where o.company_id = p_company_id and o.id = v_o.id and o.status = 'posted';
  perform private.audit_event(p_company_id, 'customer_opening_undo', 'customer_openings', v_o.id, null,
    jsonb_build_object('customer_id', v_o.customer_id, 'reason', v_reason, 'entry_id', v_o.journal_entry_id, 'undo_entry_id', v_entry));
  return jsonb_build_object('id', v_o.id, 'status', 'undone', 'undo_entry_id', v_entry);
end $$;
revoke execute on function public.customer_opening_undo(uuid, uuid, text) from public, anon;
grant execute on function public.customer_opening_undo(uuid, uuid, text) to authenticated;
