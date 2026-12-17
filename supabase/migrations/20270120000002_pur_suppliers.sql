-- T005 Task 3: suppliers, supplier opening balances, supplier import, and the party existence check (plan-T005 task-3 brief; owner decisions
-- of 2026-12-11: q1 = an opening line is due on the opening date + the supplier's payment terms, an advance paid to a supplier before Mizan
-- (a debit opening) is deferred, a new advance is a payment without an invoice on the supplier's account).
-- New tables: suppliers, supplier_openings, supplier_opening_lines.
-- New RPCs (added to scripts/rpc-signatures.json): supplier_upsert, supplier_deactivate, supplier_statement, supplier_opening_set,
--   supplier_opening_undo, import_suppliers_validate, import_suppliers_apply.
-- Redefined (same signatures, security definer, search_path and grants; changes marked "T5-3"):
--   private.journal_line_counterparty (latest earlier body: 20261215000004_acc_journals.sql) - also checks the party exists;
--   public.voucher_save_draft (latest earlier body: 20261218000002_acc_control_accounts.sql) - refuses a party that does not exist;
--   public.journal_save_draft and private.opening_rows (latest earlier bodies: 20261218000005_acc_cost_confidentiality.sql; fix round 1, I2) -
--   refuse it with the line / row that names it.
-- Changed policy: import_jobs_select (latest: 20270120000001 D) - a suppliers import job is read with purchases.suppliers.manage.
-- No new private helper.
-- Decisions:
--  A. suppliers: company-wide (no branch restriction: a supplier sells to the company), company_id, composite keys, RLS enabled and forced,
--     the audit trigger, a select-only grant, no write grant. Code unique per company, case-insensitive (lower(code), as customers). Read by a
--     member holding ANY purchases.* right (purchases.suppliers.manage, .invoice.post, .order.create, .payment.post, .return.post); a cashier
--     or storekeeper without one reads nothing. Balances are not on the table (journal_lines with party_type 'supplier').
--  B. supplier_upsert(p_company_id, p_supplier) - purchases.suppliers.manage. p_supplier {id?, code?, name, phone?, address?, currency
--     ('SDG'|'USD'), payment_terms_days?, notes?, is_active?}; create: name required, code defaults to the next S00001 of the company
--     (serialized per company by an advisory lock); update: only the keys present change, a json null clears a nullable field. Errors:
--     VALIDATION_FAILED {errors:[{field, code}]}, DUPLICATE {field:'code'} (also when the code index refuses the write; fix round 1), NOT_FOUND, IN_USE {field:'currency', reason:'has_entries'}
--     (the currency of a supplier with ledger lines is fixed). Result {id, code, created}.
--  C. supplier_deactivate(p_company_id, p_supplier_id) - purchases.suppliers.manage. Allowed with a balance; the supplier stays payable and
--     returnable (vouchers and, later, purchase returns accept it), and the purchase invoice / order of T005 Tasks 3b-4 refuse it
--     (supplier_id/inactive); supplier_opening_set refuses it here (supplier_id/inactive). Already inactive = no change. Reactivate with
--     supplier_upsert {id, is_active:true}. Audit supplier_deactivate. Result {id, is_active:false}.
--  D. supplier_statement(p_company_id, p_supplier_id, p_from, p_to) - STABLE, the customer_statement pattern. Authorized with
--     inventory.cost.view (owner rule q8: purchase amounts are cost) AND any purchases.* right (else INSUFFICIENT_PERMISSION
--     {permission:'purchases.suppliers.manage'}). Amounts in the supplier's currency (SDG supplier: debit / credit; USD supplier: the
--     amount_currency of its USD lines). The balance is what WE OWE: credit - debit (positive = payable). A branch-limited member sees the
--     lines of his branches only (branch_scoped). At most 2000 rows (truncated). Result {supplier:{id, code, name, currency}, from, to,
--     currency, opening_balance, rows:[{entry_id, number, entry_date, line_no, source_type, description, memo, branch_id, debit, credit,
--     balance}], totals:{debit, credit}, closing_balance, truncated, branch_scoped}.
--  E. Openings: the mirror of customer_opening_set / customer_opening_undo (20270113000005, its decisions A-I), with these differences only:
--     * the party is the supplier (supplier_id/required | invalid | not_found | inactive | already_opened {opening_id}); a supplier has no
--       branch restriction, so there is no branch_not_allowed;
--     * the entry (source_type 'supplier_opening'): one CREDIT line per payload line on the ap key of the branch (party = the supplier; journal
--       line_no = the payload line_no) and ONE DEBIT line on opening_balance (3214) for their SDG sum; a USD supplier's lines in USD at the
--       rate of the opening date (private.sales_rate_at, the receipts' rule);
--     * due date (owner q1, mirror of O38): a line's due_date, else the opening date + the supplier's payment_terms_days (null terms = no due
--       date); stored as given (null = that rule), so the supplier open items of T005 Task 6 read it exactly as customer_open_items reads a
--       customer opening line;
--     * a negative amount is a debit opening (an advance paid to the supplier before Mizan): deferred (owner q1, as O40),
--       {line, field:'amount', code:'credit_not_supported'};
--     * undo (owner, accounting.opening; opening lock, supplier row, opening row; DOCUMENT_NOT_DRAFT; O12 period/year_closed) is refused when
--       anything has been PAID or RETURNED against the supplier: any debit line with party = the supplier in a posted entry that is not a
--       reversal (opening_id/not_reversible {reason:'paid'}). Before Task 4 there is no purchase invoice, so every such debit can only have
--       gone to the opening (oldest debt first); Task 6, which builds the supplier open items, may narrow the rule to "the opening still owes
--       its whole amount" (the customer rule) without changing the signature;
--     * reads: any purchases.* right or accounting.opening, and the opening's branch (the brief's RLS rule), AND inventory.cost.view (fix round 1,
--       controller ruling on owner decision q8: what the company owes for purchases is cost);
--     * results and audit events as the customer ones (supplier_opening_set / supplier_opening_undo), built in the function (no helper).
--  F. Import (the import_customers pattern, 20270120000001 C): import_suppliers_validate (purchases.suppliers.manage, p_write false) and
--     import_suppliers_apply (purchases.suppliers.manage; accounting.opening when a row has a balance, checked first). Row keys: name
--     (required), phone, address, currency, payment_terms_days, notes, opening_balance, branch (the branch of the opening balance: name_ar,
--     code or name_en; blank = the caller's only branch, else the company's only active branch, else opening_balance/branch_required; per
--     value not_found | inactive | out_of_scope). Same name and phone twice in the file = duplicate_row; an existing supplier with the same
--     name and phone = name/duplicate; the key is lower(trimmed name) | the phone's digits and '+', and the existing suppliers' keys are read
--     ONCE before the rows (fix round 1, I1, as import_customers in 3670f0c). At most 500 rows may carry an opening balance ({field:'rows',
--     code:'too_many_openings', max:500}; each posts an entry). apply: lock 'import_suppliers:<company>', replay by request_id (same user + same rows = stored result
--     with replayed:true; another user = DUPLICATE; other rows = request_id/conflict), 10 per hour per company (private.hit), validate, then
--     per row supplier_upsert and supplier_opening_set (request id md5(job:row)); the S00001 codes are allocated once under the code lock and
--     passed explicitly (no code scan per row); a row's refusal is raised with {row} and rolls everything back (a non-P0001 error keeps its
--     SQLSTATE and carries {row, detail}). One import_jobs row (kind 'suppliers'), audit import_suppliers_apply {rows, suppliers, openings}. Results as import_customers_*
--     with `suppliers` in place of `customers`.
--  G. Party existence (P23, closes the gap of 20261215000004 / 20261218000002): private.journal_line_counterparty (BEFORE INSERT on
--     journal_lines, every writer: post_journal, journal_post, voucher_post, the documents) also refuses a line whose party does not exist in
--     the company: customer in public.customers, supplier in public.suppliers - VALIDATION_FAILED {errors:[{field:'party_id', code:'not_found',
--     line}]}. voucher_save_draft refuses it on save ({field:'party_id', code:'not_found'}), so a direct RPC call cannot make a payment to a
--     random "supplier"; journal_save_draft refuses it on save ({field:'party_id', code:'not_found', line:<index of the line>}) and
--     private.opening_rows reports it at validate ({row, field:'party_id', code:'not_found'}) (fix round 1, I2). employee: unchanged here; T005 Task 7 adds public.employees and the same check (until then an employee party is not
--     validated - the existing behaviour, no regression).
--  H. Precondition (plan L1): every existing voucher / journal line with party_type 'supplier' or 'employee' is an orphan (no table held
--     them), and so is a customer party that is not a customer. The guard block below aborts the whole migration naming the companies and
--     the counts when any exists; nothing is applied and the owner decides. Clean data writes nothing.
set local lock_timeout = '5s';

-- ==== BEGIN GUARD T005-3 ====
do $$
declare
  v_msg text;
begin
  select string_agg(format('company %s: %s %s orphan %s', x.company_id, x.n, x.what, x.ptype), '; ' order by x.company_id, x.what, x.ptype)
    into v_msg
    from (select l.company_id, 'journal_lines' as what, l.party_type as ptype, count(*) as n
            from public.journal_lines l
           where l.party_type in ('supplier', 'employee')
              or (l.party_type = 'customer'
                  and not exists (select 1 from public.customers c where c.company_id = l.company_id and c.id = l.party_id))
           group by l.company_id, l.party_type
          union all
          select v.company_id, 'vouchers', v.party_type, count(*)
            from public.vouchers v
           where v.party_type in ('supplier', 'employee')
              or (v.party_type = 'customer'
                  and not exists (select 1 from public.customers c where c.company_id = v.company_id and c.id = v.party_id))
           group by v.company_id, v.party_type) x;
  if v_msg is not null then
    raise exception 'T005-3 precondition (plan L1): party rows without a party - %', v_msg;
  end if;
end $$;
-- ==== END GUARD T005-3 ====

-- ================================================================ suppliers (decision A)
create table public.suppliers (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  code               text not null check (btrim(code) <> '' and char_length(code) <= 30 and code !~ '[[:space:]]'),
  name               text not null check (btrim(name) <> '' and char_length(name) <= 200),
  phone              text check (phone is null or phone ~ '^[+0-9][0-9 ()+-]{3,29}$'),
  address            text check (address is null or char_length(address) <= 500),
  currency           text not null default 'SDG' check (currency in ('SDG', 'USD')),
  payment_terms_days int check (payment_terms_days is null or payment_terms_days between 0 and 3650),
  notes              text check (notes is null or char_length(notes) <= 1000),
  is_active          boolean not null default true,
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  unique (company_id, id)
);
create unique index suppliers_company_code_uq on public.suppliers (company_id, lower(code));
create index suppliers_phone_idx on public.suppliers (company_id, phone) where phone is not null;
create index suppliers_name_trgm_idx on public.suppliers using gin (name extensions.gin_trgm_ops);

alter table public.suppliers enable row level security;
alter table public.suppliers force row level security;
revoke all on public.suppliers from public, anon, authenticated;
grant select on public.suppliers to authenticated;
create policy suppliers_select on public.suppliers for select to authenticated
  using ((select private.has_permission(company_id, 'purchases.suppliers.manage'))
         or (select private.has_permission(company_id, 'purchases.invoice.post'))
         or (select private.has_permission(company_id, 'purchases.order.create'))
         or (select private.has_permission(company_id, 'purchases.payment.post'))
         or (select private.has_permission(company_id, 'purchases.return.post')));
create trigger audit_suppliers after insert or update or delete on public.suppliers
  for each row execute function private.audit_trigger();

-- ================================================================ supplier_openings, supplier_opening_lines (decision E)
create table public.supplier_openings (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete restrict,
  supplier_id       uuid not null,
  branch_id         uuid not null,
  status            text not null default 'posted' check (status in ('posted', 'undone')),
  entry_date        date not null,
  currency          text not null check (currency in ('SDG', 'USD')),
  amount            numeric(20, 4) not null check (amount > 0),              -- in the supplier's currency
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
  foreign key (company_id, supplier_id) references public.suppliers (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, journal_entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, undo_entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create index supplier_openings_supplier_idx on public.supplier_openings (company_id, supplier_id);
create unique index supplier_openings_live_uq on public.supplier_openings (company_id, supplier_id) where status = 'posted';
create index supplier_openings_branch_idx on public.supplier_openings (company_id, branch_id);
create index supplier_openings_entry_idx on public.supplier_openings (company_id, journal_entry_id);
create index supplier_openings_undo_entry_idx on public.supplier_openings (company_id, undo_entry_id);
create unique index supplier_openings_request_uq on public.supplier_openings (company_id, client_request_id);

create table public.supplier_opening_lines (
  company_id uuid not null references public.companies (id) on delete restrict,
  opening_id uuid not null,
  line_no    int not null check (line_no between 1 and 200),                 -- = the journal line_no of its ap credit line
  amount     numeric(20, 4) not null check (amount > 0),
  due_date   date,                                                           -- null = the opening date + the supplier's terms (q1)
  reference  text check (reference is null or (btrim(reference) <> '' and char_length(reference) <= 60)),
  primary key (company_id, opening_id, line_no),
  foreign key (company_id, opening_id) references public.supplier_openings (company_id, id) on delete restrict
);

alter table public.supplier_openings enable row level security;
alter table public.supplier_openings force row level security;
alter table public.supplier_opening_lines enable row level security;
alter table public.supplier_opening_lines force row level security;
revoke all on public.supplier_openings, public.supplier_opening_lines from public, anon, authenticated;
grant select on public.supplier_openings, public.supplier_opening_lines to authenticated;
create policy supplier_openings_select on public.supplier_openings for select to authenticated
  using ((select private.has_permission(company_id, 'inventory.cost.view'))   -- fix round 1 (controller ruling, q8): amounts owed for purchases are cost
         and ((select private.has_permission(company_id, 'accounting.opening'))
          or (select private.has_permission(company_id, 'purchases.suppliers.manage'))
          or (select private.has_permission(company_id, 'purchases.invoice.post'))
          or (select private.has_permission(company_id, 'purchases.order.create'))
          or (select private.has_permission(company_id, 'purchases.payment.post'))
          or (select private.has_permission(company_id, 'purchases.return.post')))
         and (select private.can_access_branch(company_id, branch_id)));
-- a line is read with its opening (the subquery runs under the policy above)
create policy supplier_opening_lines_select on public.supplier_opening_lines for select to authenticated
  using (exists (select 1 from public.supplier_openings o where o.company_id = supplier_opening_lines.company_id and o.id = supplier_opening_lines.opening_id));
create trigger audit_supplier_openings after insert or update or delete on public.supplier_openings
  for each row execute function private.audit_trigger();
create trigger audit_supplier_opening_lines after insert or update or delete on public.supplier_opening_lines
  for each row execute function private.audit_trigger();

-- ================================================================ import_jobs_select (latest: 20270120000001 D; decision F)
drop policy import_jobs_select on public.import_jobs;
create policy import_jobs_select on public.import_jobs for select to authenticated
  using (case when kind = 'customers' then (select private.has_permission(company_id, 'sales.customers.manage'))
              when kind = 'suppliers' then (select private.has_permission(company_id, 'purchases.suppliers.manage'))   -- T5-3
              else (select private.has_permission(company_id, 'inventory.items.manage')) end);

-- ================================================================ private.journal_line_counterparty (latest earlier body: 20261215000004; decision G)
-- A line carries counterparty_branch_id exactly when its account is the company's interbranch account (1155), whoever
-- writes it. T5-3: a line's party exists in the company (customer / supplier; employee from Task 7). SECURITY DEFINER: reads the account
-- and the party whatever the inserting role may see.
create or replace function private.journal_line_counterparty()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_ib boolean;
begin
  select a.system_key is not distinct from 'interbranch' into v_ib
    from public.accounts a where a.company_id = new.company_id and a.id = new.account_id;
  if coalesce(v_ib, false) <> (new.counterparty_branch_id is not null) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object(
        'field', 'counterparty_branch_id', 'code', case when coalesce(v_ib, false) then 'required' else 'not_allowed' end,
        'line', new.line_no)))::text;
  end if;
  -- T5-3 (P23): the party exists in the company
  if (new.party_type = 'customer'
      and not exists (select 1 from public.customers c where c.company_id = new.company_id and c.id = new.party_id))
     or (new.party_type = 'supplier'
      and not exists (select 1 from public.suppliers s where s.company_id = new.company_id and s.id = new.party_id)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object(
        'field', 'party_id', 'code', 'not_found', 'line', new.line_no)))::text;
  end if;
  return new;
end $$;
revoke execute on function private.journal_line_counterparty() from public, anon, authenticated;

-- ================================================================ voucher_save_draft (latest earlier body: 20261218000002; decision G)
-- Unchanged except the marked T5-3 block: a customer / supplier party must exist in the company (party_id/not_found).
create or replace function public.voucher_save_draft(p_company_id uuid, p_voucher jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_type text;
  v_perm text;
  v_id uuid;
  v_cur public.vouchers%rowtype;
  v_cash public.cash_accounts%rowtype;
  v_to public.cash_accounts%rowtype;
  v_cash_id uuid;
  v_to_id uuid;
  v_counter uuid;
  v_cfield text;
  v_acc public.accounts%rowtype;
  v_ptype text;
  v_pid uuid;
  v_amount numeric;
  v_date date;
  v_ref text;
  v_notes text;
  v_att text;
  v_allocs jsonb := null;
  v_a jsonb;
  v_i int := 0;
  v_sum numeric := 0;
  v_seen text[] := '{}';
  v_dtype text;
  v_did uuid;
  v_aamt numeric;
  v_old_to uuid;
  v_currency text;
  v_has_party boolean;
  v_req uuid;                      -- T002A
  v_replay boolean := false;       -- T002A
  v_date_given boolean := false;   -- T002A
  v_cname text;                    -- T002A
  v_cur_to uuid;                   -- T002A
  v_soft int := 0;                 -- T002D: errors that only reflect today's state
begin
  -- the type chooses the permission
  if p_voucher is not null and jsonb_typeof(p_voucher) = 'object' and jsonb_typeof(p_voucher -> 'type') = 'string'
     and (p_voucher ->> 'type') in ('receipt', 'payment', 'transfer', 'expense') then
    v_type := p_voucher ->> 'type';
  end if;
  v_perm := case when v_type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end;
  perform private.authorize(p_company_id, v_perm);

  if p_voucher is null or jsonb_typeof(p_voucher) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'voucher', 'code', 'invalid')))::text;
  end if;
  if v_type is null then
    v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'invalid');
  end if;

  -- an existing draft: lock it, the caller must cover its branches, it must still be a draft, its type is fixed
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_voucher ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  -- T002A: the request id (only for a new voucher; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_voucher -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_voucher -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_voucher -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_voucher ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  if v_id is not null then
    select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
    if v_cur.to_cash_account_id is not null then
      select c.branch_id into v_old_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
      perform private.authorize(p_company_id, 'cash.vouchers.post', v_old_to);
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    if v_type is not null and v_type <> v_cur.type then
      v_errors := v_errors || jsonb_build_object('field', 'type', 'code', 'immutable');
    end if;
  end if;

  -- the boxes (scope is checked the moment a box is found)
  if coalesce(jsonb_typeof(p_voucher -> 'cash_account_id'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'required');
  else
    begin
      if jsonb_typeof(p_voucher -> 'cash_account_id') <> 'string' then raise exception 'x'; end if;
      v_cash_id := (p_voucher ->> 'cash_account_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'invalid');
    end;
  end if;
  if v_cash_id is not null then
    select * into v_cash from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cash_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'not_found');
      v_soft := v_soft + 1;   -- T002D
      v_cash_id := null;
    else
      perform private.authorize(p_company_id, v_perm, v_cash.branch_id);
      if not v_cash.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'cash_account_id', 'code', 'inactive');
        v_soft := v_soft + 1;   -- T002D
      end if;
    end if;
  end if;

  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'required');
    else
      begin
        if jsonb_typeof(p_voucher -> 'to_cash_account_id') <> 'string' then raise exception 'x'; end if;
        v_to_id := (p_voucher ->> 'to_cash_account_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'invalid');
      end;
    end if;
    if v_to_id is not null then
      select * into v_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_to_id;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_found');
        v_soft := v_soft + 1;   -- T002D
        v_to_id := null;
      else
        perform private.authorize(p_company_id, v_perm, v_to.branch_id);
        if v_to.id = v_cash_id then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'same_account');
        elsif v_cash_id is not null and v_to.currency <> v_cash.currency then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'currency_mismatch');
        elsif not v_to.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        end if;
      end if;
    end if;
  elsif coalesce(jsonb_typeof(p_voucher -> 'to_cash_account_id'), 'null') <> 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'to_cash_account_id', 'code', 'not_allowed');
  end if;
  v_currency := v_cash.currency;

  -- amount (JSON number, > 0; SDG 2 decimals, USD 4)
  if coalesce(jsonb_typeof(p_voucher -> 'amount'), 'null') = 'null' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required');
  elsif jsonb_typeof(p_voucher -> 'amount') <> 'number' then
    v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
  else
    v_amount := (p_voucher ->> 'amount')::numeric;
    if v_amount <= 0 or v_amount >= 1000000000000
       or (v_currency is not null and v_amount <> round(v_amount, case when v_currency = 'SDG' then 2 else 4 end)) then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid');
      v_amount := null;
    end if;
  end if;

  -- date
  if coalesce(jsonb_typeof(p_voucher -> 'voucher_date'), 'null') = 'null' then
    select coalesce(v_cur.voucher_date, (now() at time zone c.timezone)::date) into v_date
      from public.companies c where c.id = p_company_id;
  else
    begin
      if jsonb_typeof(p_voucher -> 'voucher_date') <> 'string' or (p_voucher ->> 'voucher_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'x';
      end if;
      v_date := (p_voucher ->> 'voucher_date')::date;
      v_date_given := true;   -- T002A
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'voucher_date', 'code', 'invalid');
    end;
  end if;

  -- texts
  if coalesce(jsonb_typeof(p_voucher -> 'reference'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'reference') = 'string' and char_length(btrim(p_voucher ->> 'reference')) <= 120 then
      v_ref := nullif(btrim(p_voucher ->> 'reference'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'reference', 'code', 'invalid');
    end if;
  end if;
  if coalesce(jsonb_typeof(p_voucher -> 'notes'), 'null') <> 'null' or coalesce(jsonb_typeof(p_voucher -> 'note'), 'null') <> 'null' then
    if jsonb_typeof(coalesce(p_voucher -> 'notes', p_voucher -> 'note')) = 'string'
       and char_length(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note'))) <= 500 then
      v_notes := nullif(btrim(coalesce(p_voucher ->> 'notes', p_voucher ->> 'note')), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  -- attachment: a path inside the company's own storage prefix (the string only; no bucket is touched here)
  if coalesce(jsonb_typeof(p_voucher -> 'attachment_path'), 'null') <> 'null' then
    if jsonb_typeof(p_voucher -> 'attachment_path') = 'string'
       and char_length(p_voucher ->> 'attachment_path') <= 500
       and (p_voucher ->> 'attachment_path') like (p_company_id::text || '/_%')
       and (p_voucher ->> 'attachment_path') !~ '(^|/)\.\.?(/|$)|//|\\' then
      v_att := p_voucher ->> 'attachment_path';
    else
      v_errors := v_errors || jsonb_build_object('field', 'attachment_path', 'code', 'invalid');
    end if;
  end if;

  -- party
  v_has_party := coalesce(jsonb_typeof(p_voucher -> 'party_type'), 'null') <> 'null'
              or coalesce(jsonb_typeof(p_voucher -> 'party_id'), 'null') <> 'null';
  if v_has_party then
    if v_type in ('expense', 'transfer') then
      v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'not_allowed');
    else
      begin
        if jsonb_typeof(p_voucher -> 'party_type') is distinct from 'string'
           or (p_voucher ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(p_voucher -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := p_voucher ->> 'party_type';
        v_pid := (p_voucher ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'invalid');
      end;
      -- T5-3 (P23): the party must exist in the company. customer: public.customers, supplier: public.suppliers (never deleted, so this
      -- is a payload error, not a soft one); employee: checked from T005 Task 7, when public.employees exists.
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_pid))) then
        v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found');
      end if;
    end if;
  end if;

  -- the counter account: an expense category, or the other side of a party-less receipt / payment
  v_cfield := case when v_type = 'expense' then 'category_account_id' else 'counter_account_id' end;
  if v_type = 'transfer' then
    if coalesce(jsonb_typeof(p_voucher -> 'counter_account_id'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'counter_account_id', 'code', 'not_allowed');
    end if;
  elsif v_type is not null then
    if coalesce(jsonb_typeof(p_voucher -> v_cfield), 'null') = 'null' then
      if v_type = 'expense' or not v_has_party then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'required');
      end if;
    elsif v_has_party and v_type <> 'expense' then
      v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'conflict');
    else
      begin
        if jsonb_typeof(p_voucher -> v_cfield) <> 'string' then raise exception 'x'; end if;
        v_counter := (p_voucher ->> v_cfield)::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'invalid');
      end;
      if v_counter is not null then
        select * into v_acc from public.accounts a where a.company_id = p_company_id and a.id = v_counter;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_found');
          v_soft := v_soft + 1;   -- T002D
          v_counter := null;
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'group');
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'inactive');
          v_soft := v_soft + 1;   -- T002D
        elsif v_type = 'expense' and v_acc.type <> 'expense' then
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_expense');
        elsif v_type = 'expense' and v_acc.system_key is not null then
          -- final review S2: never an engine account (fx_loss 5511, cogs 5111, salaries 5211, ...)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        elsif v_type <> 'expense' and (v_acc.system_key is not null or v_acc.is_control   -- CA
              or exists (select 1 from public.cash_accounts c where c.company_id = p_company_id and c.account_id = v_acc.id)) then
          -- never a box / bank account (it would move another branch's cash) nor a system account (control accounts)
          v_errors := v_errors || jsonb_build_object('field', v_cfield, 'code', 'not_allowed');
        end if;
      end if;
    end if;
  end if;

  -- allocations: only a customer receipt or a supplier payment settles documents (existence is checked at posting)
  if coalesce(jsonb_typeof(p_voucher -> 'allocations'), 'null') <> 'null' then
    if not ((v_type = 'receipt' and v_ptype = 'customer') or (v_type = 'payment' and v_ptype = 'supplier')) then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'not_allowed');
    elsif jsonb_typeof(p_voucher -> 'allocations') <> 'array' then
      v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid');
    else
      v_allocs := '[]'::jsonb;
      for v_a in select e from jsonb_array_elements(p_voucher -> 'allocations') e loop
        v_i := v_i + 1;
        begin
          if jsonb_typeof(v_a) <> 'object' or jsonb_typeof(v_a -> 'document_type') is distinct from 'string'
             or jsonb_typeof(v_a -> 'document_id') is distinct from 'string' or jsonb_typeof(v_a -> 'amount') is distinct from 'number' then
            raise exception 'x';
          end if;
          v_dtype := v_a ->> 'document_type';
          v_did := (v_a ->> 'document_id')::uuid;
          v_aamt := (v_a ->> 'amount')::numeric;
          if v_aamt <= 0 or v_aamt <> round(v_aamt, 4) or v_aamt >= 1000000000000
             or (v_dtype || ':' || v_did::text) = any (v_seen) then
            raise exception 'x';
          end if;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'invalid', 'line', v_i);
          continue;
        end;
        v_seen := v_seen || (v_dtype || ':' || v_did::text);
        if not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'unknown_document_type', 'line', v_i);
          continue;
        elsif not exists (select 1 from private.settlement_sources s where s.document_type = v_dtype and s.party_type = v_ptype) then
          v_errors := v_errors || jsonb_build_object('field', 'allocations', 'code', 'party_mismatch', 'line', v_i);
          continue;
        end if;
        v_sum := v_sum + v_aamt;
        v_allocs := v_allocs || jsonb_build_object('document_type', v_dtype, 'document_id', v_did, 'amount', v_aamt);
      end loop;
      if jsonb_array_length(v_allocs) = 0 then
        v_allocs := null;
      end if;
    end if;
  end if;

  -- T002D: payload-shape errors refuse at once; errors that only reflect today's state do not refuse a repeat of an
  -- earlier save of the same request (looked up first) and are raised only for a NEW voucher
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  if v_id is null then
    -- T002A: a repeat of an earlier save of the same request
    if v_req is not null then
      select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
      v_replay := found;
    end if;
    if not v_replay and jsonb_array_length(v_errors) > 0 then   -- T002D
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.vouchers (id, company_id, branch_id, type, status, voucher_date, cash_account_id, to_cash_account_id,
                                     counter_account_id, party_type, party_id, currency, exchange_rate, amount, reference, notes,
                                     attachment_path, draft_allocations, created_by, client_request_id)
        values (v_id, p_company_id, v_cash.branch_id, v_type, 'draft', v_date, v_cash.id, v_to_id, v_counter, v_ptype, v_pid,
                v_cash.currency, case when v_cash.currency = 'SDG' then 1 end, v_amount, v_ref, v_notes, v_att, v_allocs, auth.uid(), v_req);
      exception when unique_violation then
        -- T002A: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'vouchers_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.vouchers v where v.company_id = p_company_id and v.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002A: the caller must cover the stored voucher's branches, as for an existing draft
      perform private.authorize(p_company_id, case when v_cur.type = 'expense' then 'cash.expense.post' else 'cash.vouchers.post' end, v_cur.branch_id);
      if v_cur.to_cash_account_id is not null then
        select c.branch_id into v_cur_to from public.cash_accounts c where c.company_id = p_company_id and c.id = v_cur.to_cash_account_id;
        perform private.authorize(p_company_id, 'cash.vouchers.post', v_cur_to);
      end if;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_cur.status = 'cancelled'   -- T002D: a cancelled voucher is not "the same request": the form takes a new key
         or v_cur.type is distinct from v_type or v_cur.amount is distinct from v_amount
         or v_cur.cash_account_id is distinct from v_cash.id or v_cur.to_cash_account_id is distinct from v_to_id
         or v_cur.counter_account_id is distinct from v_counter
         or v_cur.party_type is distinct from v_ptype or v_cur.party_id is distinct from v_pid
         or (v_date_given and v_cur.voucher_date is distinct from v_date) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.vouchers v
       set branch_id = v_cash.branch_id, voucher_date = v_date, cash_account_id = v_cash.id, to_cash_account_id = v_to_id,
           counter_account_id = v_counter, party_type = v_ptype, party_id = v_pid, currency = v_cash.currency,
           exchange_rate = case when v_cash.currency = 'SDG' then 1 end, amount = v_amount, reference = v_ref, notes = v_notes,
           attachment_path = v_att, draft_allocations = v_allocs, updated_at = now(), updated_by = auth.uid()
     where v.company_id = p_company_id and v.id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

revoke execute on function public.voucher_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.voucher_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ journal_save_draft (latest earlier body: 20261218000005; decision G, fix round 1 I2)
-- Unchanged except the marked T5-3 block: a customer / supplier party of a line must exist in the company, refused at save
-- ({field:'party_id', code:'not_found', line:<index>}).
create or replace function public.journal_save_draft(p_company_id uuid, p_entry jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_branch uuid;
  v_date date;
  v_desc text;
  v_lines jsonb := '[]'::jsonb;
  v_line jsonb;
  v_i int := 0;
  v_lb uuid;
  v_acc public.accounts%rowtype;
  v_branches uuid[] := '{}';
  v_cur public.journal_entries%rowtype;
  v_b uuid;
  v_req uuid;                        -- T002D
  v_replay boolean := false;         -- T002D
  v_soft int := 0;                   -- T002D: errors that only reflect today's state (account not found / group / inactive)
  v_cname text;                      -- T002D
  v_canon jsonb[] := '{}';           -- T002D: canonical lines, [1] = the payload, [2] = the stored entry
  v_arr jsonb;                       -- T002D
  v_n int;                           -- T002D
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  if p_entry is null or jsonb_typeof(p_entry) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'entry', 'code', 'invalid')))::text;
  end if;

  if coalesce(jsonb_typeof(p_entry -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_entry -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_entry ->> 'id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'id', 'code', 'invalid');
    end;
  end if;
  -- T002D: the request id (only for a new entry; an existing draft keeps its stored value)
  if coalesce(jsonb_typeof(p_entry -> 'id'), 'null') = 'null' and coalesce(jsonb_typeof(p_entry -> 'request_id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_entry -> 'request_id') <> 'string' then raise exception 'x'; end if;
      v_req := (p_entry ->> 'request_id')::uuid;
    exception when others then
      v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
    end;
  end if;
  begin
    if jsonb_typeof(p_entry -> 'branch_id') is distinct from 'string' then raise exception 'x'; end if;
    v_branch := (p_entry ->> 'branch_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid');
  end;
  begin
    if jsonb_typeof(p_entry -> 'entry_date') is distinct from 'string'
       or (p_entry ->> 'entry_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'x';
    end if;
    v_date := (p_entry ->> 'entry_date')::date;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'entry_date', 'code', 'invalid');
  end;
  if coalesce(jsonb_typeof(p_entry -> 'description'), 'null') <> 'null' then
    if jsonb_typeof(p_entry -> 'description') = 'string' and char_length(btrim(p_entry ->> 'description')) <= 500 then
      v_desc := nullif(btrim(p_entry ->> 'description'), '');
    else
      v_errors := v_errors || jsonb_build_object('field', 'description', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_entry -> 'lines'), 'null') <> 'null' then
    if jsonb_typeof(p_entry -> 'lines') <> 'array' or jsonb_array_length(p_entry -> 'lines') > 1000 then
      v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
    else
      v_lines := p_entry -> 'lines';
    end if;
  end if;

  for v_line in select e from jsonb_array_elements(v_lines) e loop
    v_i := v_i + 1;
    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'line', 'code', 'invalid', 'line', v_i);
      continue;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'branch_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'branch_id') <> 'string' then raise exception 'x'; end if;
        v_lb := (v_line ->> 'branch_id')::uuid;
        v_branches := v_branches || v_lb;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'account_key'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'account_key') <> 'string' then
        v_errors := v_errors || jsonb_build_object('field', 'account_key', 'code', 'invalid', 'line', v_i);
      elsif v_line ->> 'account_key' in ('current_year_earnings', 'interbranch') then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
      -- CA: a key whose mapping (company-level or any branch's) is a control account (ar / ap / inventory by default)
      elsif exists (select 1 from public.account_mappings m
                      join public.accounts ca on ca.company_id = m.company_id and ca.id = m.account_id
                     where m.company_id = p_company_id and m.key = v_line ->> 'account_key' and ca.is_control) then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', v_i);
        v_soft := v_soft + 1;
      end if;
    elsif coalesce(jsonb_typeof(v_line -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'account_id') <> 'string' then raise exception 'x'; end if;
        select * into v_acc from public.accounts a
         where a.company_id = p_company_id and a.id = (v_line ->> 'account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'not_found', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif v_acc.system_key in ('current_year_earnings', 'interbranch') then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'group', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'inactive', 'line', v_i);
          v_soft := v_soft + 1;   -- T002D
        elsif v_acc.is_control then
          -- CA: control accounts (1141 / 1131 / 2111 / 1133) take no manual line; today's state like the checks above,
          -- so a repeat of an earlier save of the same request is still answered by the replay
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'control_account', 'line', v_i);
          v_soft := v_soft + 1;
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
    -- T5-3 (P23, fix round 1 I2): a well-formed customer / supplier party must exist in the company, refused at save with its line
    -- (the shape of the party stays post_journal's check at posting; parties are never deleted, so this is a payload error, not a soft one;
    -- employee: T005 Task 7)
    if jsonb_typeof(v_line -> 'party_type') = 'string' and (v_line ->> 'party_type') in ('customer', 'supplier')
       and jsonb_typeof(v_line -> 'party_id') = 'string'
       and (v_line ->> 'party_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and ((v_line ->> 'party_type') = 'customer'
            and not exists (select 1 from public.customers c where c.company_id = p_company_id and c.id = (v_line ->> 'party_id')::uuid)
            or (v_line ->> 'party_type') = 'supplier'
            and not exists (select 1 from public.suppliers s where s.company_id = p_company_id and s.id = (v_line ->> 'party_id')::uuid)) then
      v_errors := v_errors || jsonb_build_object('field', 'party_id', 'code', 'not_found', 'line', v_i);
    end if;
  end loop;

  -- T002D: payload-shape errors refuse at once. Errors that only reflect today's state of an account do not refuse a repeat
  -- of an earlier save of the same request: it is looked up first, and they are raised only for a NEW entry.
  if jsonb_array_length(v_errors) > v_soft
     or (jsonb_array_length(v_errors) > 0 and (v_id is not null or v_req is null)) then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;
  if v_id is null and v_req is not null then
    select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.client_request_id = v_req;
    v_replay := found;
    if not v_replay and jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_errors)::text;
    end if;
  end if;

  -- an existing draft: the caller must also cover the branches it already has
  if v_id is not null then
    select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.id = v_id for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    if v_cur.status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_cur.status)::text;
    end if;
    v_branches := v_branches || v_cur.branch_id
      || array(select (e ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_cur.draft_lines, '[]'::jsonb)) e
                where jsonb_typeof(e -> 'branch_id') = 'string');
  end if;
  for v_b in select distinct u from unnest(v_branches || v_branch) u loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;

  -- CC (R22): an existing restricted draft of somebody else is not overwritten by a caller without inventory.cost.view (and answers
  -- nothing about its content); the creator keeps full use of his own draft
  if v_id is not null
     and (v_cur.created_by is distinct from auth.uid() or coalesce(v_cur.updated_by, v_cur.created_by) is distinct from auth.uid())
     and not private.has_permission(p_company_id, 'inventory.cost.view')
     and private.entry_cost_restricted(p_company_id, v_cur.id, v_cur.draft_lines) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
  end if;

  if v_id is null then
    if not v_replay then
      v_id := gen_random_uuid();
      begin
        insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id,
                                            description, draft_lines, created_by, client_request_id)
        values (v_id, p_company_id, v_branch, v_date, 'draft', 'manual', v_id, v_desc, v_lines, auth.uid(), v_req);
      exception when unique_violation then
        -- T002D: a concurrent double submit lost the race on the request-id index; anything else is not ours to handle
        get stacked diagnostics v_cname = constraint_name;
        if v_req is null or v_cname is distinct from 'journal_entries_client_request_uq' then
          raise;
        end if;
        select * into v_cur from public.journal_entries e where e.company_id = p_company_id and e.client_request_id = v_req;
        if not found then
          raise;
        end if;
        v_replay := true;
      end;
    end if;
    if v_replay then
      -- T002D: the caller must cover the stored entry's branches (its own, its draft lines', its posted lines'), as for an
      -- existing draft
      for v_b in
        select v_cur.branch_id
        union
        select (e ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_cur.draft_lines, '[]'::jsonb)) e
         where jsonb_typeof(e -> 'branch_id') = 'string'
        union
        select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_cur.id
      loop
        perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
      end loop;
      -- CC (R22): a replay never says anything about a restricted entry that somebody else created
      if (v_cur.created_by is distinct from auth.uid() or coalesce(v_cur.updated_by, v_cur.created_by) is distinct from auth.uid())
         and not private.has_permission(p_company_id, 'inventory.cost.view')
         and private.entry_cost_restricted(p_company_id, v_cur.id, v_cur.draft_lines) then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
      end if;
      if v_cur.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      -- the lines compared on what the books keep: account, branch (default the entry's), side, amount in the line
      -- currency, currency (default the account's) and party. A draft keeps its lines as sent; a posted entry keeps them as
      -- its first lines, followed only by the engine's rounding / inter-branch lines.
      v_n := jsonb_array_length(v_lines);
      foreach v_arr in array array[v_lines, coalesce(v_cur.draft_lines, '[]'::jsonb)] loop
        v_canon := v_canon || (
          select coalesce(jsonb_agg(jsonb_build_object(
                   'a', x.acc,
                   'b', coalesce(case when jsonb_typeof(x.l -> 'branch_id') = 'string' then (x.l ->> 'branch_id')::uuid::text end, v_branch::text),
                   's', case when jsonb_typeof(x.l -> 'debit') = 'number' and (x.l ->> 'debit')::numeric > 0 then 'd' else 'c' end,
                   'm', case when jsonb_typeof(x.l -> 'debit') = 'number' and (x.l ->> 'debit')::numeric > 0 then (x.l ->> 'debit')::numeric
                             when jsonb_typeof(x.l -> 'credit') = 'number' then (x.l ->> 'credit')::numeric else 0 end,
                   'c', coalesce(case when jsonb_typeof(x.l -> 'currency') = 'string' then x.l ->> 'currency' end,
                                 (select a.currency from public.accounts a where a.company_id = p_company_id and a.id::text = x.acc)),
                   'pt', x.l ->> 'party_type', 'pi', lower(x.l ->> 'party_id')) order by x.n), '[]'::jsonb)
            from (select t.l, t.n,
                         case when jsonb_typeof(t.l -> 'account_key') = 'string'
                              then private.mapped_account(p_company_id,
                                     coalesce(case when jsonb_typeof(t.l -> 'branch_id') = 'string' then (t.l ->> 'branch_id')::uuid end, v_branch),
                                     t.l ->> 'account_key')::text
                              else lower(t.l ->> 'account_id') end as acc
                    from jsonb_array_elements(v_arr) with ordinality t(l, n)) x);
      end loop;
      if v_cur.status <> 'draft' then
        v_canon[2] := (select coalesce(jsonb_agg(jsonb_build_object(
                          'a', l.account_id::text, 'b', l.branch_id::text, 's', case when l.debit > 0 then 'd' else 'c' end,
                          'm', l.amount_currency, 'c', l.currency, 'pt', l.party_type, 'pi', l.party_id::text) order by l.line_no), '[]'::jsonb)
                         from public.journal_lines l
                        where l.company_id = p_company_id and l.entry_id = v_cur.id and l.line_no <= v_n);
      end if;
      if v_cur.status = 'reversed' or v_cur.entry_date is distinct from v_date or v_cur.branch_id is distinct from v_branch
         or v_canon[1] is distinct from v_canon[2]
         or (v_cur.status = 'posted' and exists (
               select 1 from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                where l.company_id = p_company_id and l.entry_id = v_cur.id and l.line_no > v_n
                  and l.counterparty_branch_id is null and a.system_key is distinct from 'rounding')) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return jsonb_build_object('id', v_cur.id, 'status', v_cur.status, 'replayed', true);
    end if;
  else
    update public.journal_entries e
       set branch_id = v_branch, entry_date = v_date, description = v_desc, draft_lines = v_lines,
           updated_at = now(), updated_by = auth.uid()
     where e.company_id = p_company_id and e.id = v_id;
  end if;

  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

revoke execute on function public.journal_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.journal_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ private.opening_rows (latest earlier body: 20261218000005; decision G, fix round 1 I2)
-- The row validator shared by opening_balances_validate and opening_balances_apply. Unchanged except the marked T5-3 block: a
-- customer / supplier party must exist in the company ({row, field:'party_id', code:'not_found'}), so validate answers it and apply refuses it
-- before anything is written.
create or replace function private.opening_rows(p_company uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_signed jsonb := '[]'::jsonb;   -- [{b: branch, s: signed base amount (debit +, credit -)}]
  v_rates jsonb := '{}'::jsonb;
  v_branches uuid[] := '{}';
  v_main uuid;
  v_open uuid;
  v_row jsonb;
  v_i int := 0;
  v_n0 int;
  v_acc public.accounts%rowtype;
  v_found boolean;
  v_ref text;
  v_branch uuid;
  v_boxb uuid;
  v_bactive boolean;
  v_btxt text;
  v_pick text;
  v_side text;
  v_amt numeric;
  v_val numeric;
  v_cur text;
  v_rate numeric;
  v_base numeric;
  v_ptype text;
  v_pid uuid;
  v_memo text;
  v_numbad boolean;
  v_net numeric := 0;
  v_b record;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(p_rows) > 1000 then
    -- the engine takes 1000 lines per entry: refused before any row is looked at (upper bound; the exact maximum
    -- also depends on how many 3214 lines the payload needs, see below)
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'rows', 'code', 'too_many_lines', 'max', 1000)))::text;
  end if;

  select b.id into v_main from public.branches b
   where b.company_id = p_company order by (b.code <> 'MAIN'), b.created_at, b.id limit 1;
  select a.id into v_open from public.accounts a where a.company_id = p_company and a.system_key = 'opening_balance';
  if v_main is null or v_open is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'chart', 'code', 'missing_account')))::text;
  end if;

  for v_row in select e from jsonb_array_elements(p_rows) e loop
    v_i := v_i + 1;
    v_n0 := jsonb_array_length(v_errors);
    v_found := false; v_branch := null; v_amt := null; v_pick := null; v_cur := null; v_rate := null;
    v_base := null; v_ptype := null; v_pid := null; v_memo := null; v_numbad := false;

    if jsonb_typeof(v_row) <> 'object' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid');
      continue;
    end if;

    -- ---------------------------------------------------------------- account
    if coalesce(jsonb_typeof(v_row -> 'account_code'), 'null') in ('string', 'number') then
      v_ref := btrim(v_row ->> 'account_code');
      select * into v_acc from public.accounts a where a.company_id = p_company and a.code = v_ref;
      v_found := found;
      if not v_found then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'not_found');
      end if;
    elsif coalesce(jsonb_typeof(v_row -> 'account_code'), 'null') <> 'null' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'invalid');
    elsif coalesce(jsonb_typeof(v_row -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_row -> 'account_id') <> 'string' then raise exception 'x'; end if;
        select * into v_acc from public.accounts a
         where a.company_id = p_company and a.id = (v_row ->> 'account_id')::uuid;
        v_found := found;
      exception when others then
        v_found := null;   -- malformed id
      end;
      if v_found is null then
        v_found := false;
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'invalid');
      elsif not v_found then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'not_found');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'required');
    end if;
    if v_found then
      -- CC (R21 b): a caller without inventory.cost.view enters no row on a cost-sensitive account (nothing is written)
      if v_acc.is_cost_sensitive and not private.has_permission(p_company, 'inventory.cost.view') then
        raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('code', 'cost_restricted')::text;
      end if;
      if v_acc.is_group then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'group');
      elsif not v_acc.is_active then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'inactive');
      elsif v_acc.is_control then
        -- CA: control accounts (1141 / 1131 / 2111 / 1133) are fed by documents and the customer / supplier / stock screens
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'control_account');
      elsif v_acc.system_key = 'goods_in_transit'
            or exists (select 1 from public.account_mappings m
                        where m.company_id = p_company and m.key = 'goods_in_transit' and m.account_id = v_acc.id) then
        -- CC (R21 a): goods in transit (the key's account and every account it is mapped to) is fed by the stock transfers only
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'system_account');
      elsif v_acc.system_key in ('current_year_earnings', 'opening_balance', 'interbranch') then
        -- 3213 belongs to the year close; 3214 receives the difference, it is never entered; 1155 (interbranch, Task 7b)
        -- only takes the engine's balancing lines
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'not_allowed');
      end if;
    end if;

    -- ---------------------------------------------------------------- branch (code or id; default = main)
    -- a cash box / bank account row defaults to the box's own branch and may not name another (final review I4)
    v_boxb := null;
    if v_found then
      select c.branch_id into v_boxb from public.cash_accounts c where c.company_id = p_company and c.account_id = v_acc.id;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'branch'), 'null') = 'null' then
      v_branch := coalesce(v_boxb, v_main);
    elsif jsonb_typeof(v_row -> 'branch') = 'string' then
      v_btxt := btrim(v_row ->> 'branch');
      if v_btxt ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        select b.id, b.is_active into v_branch, v_bactive from public.branches b
         where b.company_id = p_company and b.id = v_btxt::uuid;
      else
        select b.id, b.is_active into v_branch, v_bactive from public.branches b
         where b.company_id = p_company and b.code = v_btxt;
      end if;
      if not found then
        v_branch := null;
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'not_found');
      end if;
    else
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'invalid');
    end if;
    if v_branch is not null then
      if coalesce(jsonb_typeof(v_row -> 'branch'), 'null') = 'null' then
        select b.is_active into v_bactive from public.branches b where b.company_id = p_company and b.id = v_branch;
      end if;
      if not v_bactive then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'inactive');
      elsif v_boxb is not null and v_boxb <> v_branch then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'cash_box_branch');
      end if;
      if not v_branch = any (v_branches) then
        v_branches := v_branches || v_branch;
      end if;
    end if;

    -- ---------------------------------------------------------------- amount: exactly one side, a JSON number > 0
    foreach v_side in array array['debit', 'credit'] loop
      if coalesce(jsonb_typeof(v_row -> v_side), 'null') = 'null' then
        continue;
      end if;
      if jsonb_typeof(v_row -> v_side) <> 'number' or (v_row ->> v_side)::numeric < 0 then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', v_side, 'code', 'invalid');
        v_numbad := true;
        exit;
      end if;
      v_val := (v_row ->> v_side)::numeric;
      if v_val > 0 then
        if v_amt is not null then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'both_sides');
          v_numbad := true;
          exit;
        end if;
        v_amt := v_val;
        v_pick := v_side;
      end if;
    end loop;
    if not v_numbad and v_amt is null then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'required');
      v_numbad := true;
    end if;

    -- ---------------------------------------------------------------- currency, precision, rate
    if not v_numbad then
      if coalesce(jsonb_typeof(v_row -> 'currency'), 'null') = 'null' then
        v_cur := case when v_found then v_acc.currency else 'SDG' end;
      elsif jsonb_typeof(v_row -> 'currency') = 'string' and (v_row ->> 'currency') in ('SDG', 'USD') then
        v_cur := v_row ->> 'currency';
      else
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'invalid');
        v_numbad := true;
      end if;
    end if;
    if not v_numbad and v_found and v_acc.currency = 'USD' and v_cur <> 'USD' then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'account_currency');
      v_numbad := true;
    end if;
    if not v_numbad and (v_amt <> round(v_amt, case when v_cur = 'SDG' then 2 else 4 end) or v_amt >= 1000000000000) then
      v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'invalid');
      v_numbad := true;
    end if;
    if not v_numbad then
      if coalesce(jsonb_typeof(v_row -> 'exchange_rate'), 'null') <> 'null' then
        if jsonb_typeof(v_row -> 'exchange_rate') = 'number' then
          v_rate := (v_row ->> 'exchange_rate')::numeric;
        end if;
        if v_rate is null or v_rate <= 0 or v_rate >= 1000000000000 or v_rate <> round(v_rate, 8)
           or (v_cur = 'SDG' and v_rate <> 1) then
          v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'exchange_rate', 'code', 'invalid');
          v_numbad := true;
        end if;
      elsif v_cur = 'USD' then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'exchange_rate', 'code', 'required');
        v_numbad := true;
      else
        v_rate := 1;
      end if;
    end if;
    if not v_numbad and v_cur = 'USD' then
      if not (v_rates ? 'USD') then
        v_rates := v_rates || jsonb_build_object('USD', v_rate);
      elsif (v_rates ->> 'USD')::numeric <> v_rate then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'exchange_rate', 'code', 'conflict');
        v_numbad := true;
      end if;
    end if;
    if not v_numbad then
      v_base := private.round_money(v_amt * v_rate);
      if v_base <= 0 or v_base >= 1000000000000000 then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'amount', 'code', 'out_of_range');
        v_numbad := true;
      end if;
    end if;

    -- ---------------------------------------------------------------- party (both or neither) and memo
    if coalesce(jsonb_typeof(v_row -> 'party_type'), 'null') <> 'null'
       or coalesce(jsonb_typeof(v_row -> 'party_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_row -> 'party_type') is distinct from 'string'
           or (v_row ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(v_row -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := v_row ->> 'party_type';
        v_pid := (v_row ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'party', 'code', 'invalid');
      end;
      -- T5-3 (P23, fix round 1 I2): the party exists in the company (customer / supplier; employee: T005 Task 7), reported with its row
      if v_pid is not null
         and ((v_ptype = 'customer' and not exists (select 1 from public.customers c where c.company_id = p_company and c.id = v_pid))
              or (v_ptype = 'supplier' and not exists (select 1 from public.suppliers s where s.company_id = p_company and s.id = v_pid))) then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'party_id', 'code', 'not_found');
      end if;
    end if;
    if coalesce(jsonb_typeof(v_row -> 'memo'), 'null') <> 'null' then
      if jsonb_typeof(v_row -> 'memo') <> 'string' or char_length(v_row ->> 'memo') > 500 then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'memo', 'code', 'invalid');
      else
        v_memo := nullif(btrim(v_row ->> 'memo'), '');
      end if;
    end if;

    if jsonb_array_length(v_errors) = v_n0 then
      v_lines := v_lines || jsonb_build_object(
        'account_id', v_acc.id, 'branch_id', v_branch, v_pick, v_amt, 'currency', v_cur, 'exchange_rate', v_rate,
        'party_type', v_ptype, 'party_id', v_pid, 'memo', v_memo);
      v_signed := v_signed || jsonb_build_object('b', v_branch, 's', case when v_pick = 'debit' then v_base else -v_base end);
    end if;
  end loop;

  -- ---------------------------------------------------------------- the difference goes to 3214, per branch (C)
  if jsonb_array_length(v_errors) = 0 then
    select coalesce(sum((x ->> 's')::numeric), 0) into v_net from jsonb_array_elements(v_signed) x;
    for v_b in
      select (x ->> 'b')::uuid as branch_id, sum((x ->> 's')::numeric) as diff
        from jsonb_array_elements(v_signed) x
       group by 1 having sum((x ->> 's')::numeric) <> 0
       order by 1
    loop
      v_lines := v_lines || jsonb_build_object(
        'account_id', v_open, 'branch_id', v_b.branch_id, 'currency', 'SDG',
        case when v_b.diff > 0 then 'credit' else 'debit' end, abs(v_b.diff),
        'memo', 'فرق الأرصدة الافتتاحية');
    end loop;
    if jsonb_array_length(v_lines) > 1000 then
      v_errors := v_errors || jsonb_build_object('field', 'rows', 'code', 'too_many_lines',
        'max', 1000 - (jsonb_array_length(v_lines) - v_i));   -- rows allowed for this payload = 1000 - its 3214 lines
    end if;
  end if;

  return jsonb_build_object('errors', v_errors, 'lines', v_lines, 'branches', to_jsonb(v_branches), 'net', v_net,
                            'rows', v_i, 'opening_account_id', v_open);
end $$;

revoke execute on function private.opening_rows(uuid, jsonb) from public, anon, authenticated;

-- ================================================================ supplier_upsert (decision B)
create or replace function public.supplier_upsert(p_company_id uuid, p_supplier jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.suppliers%rowtype;
  v_code text;
  v_name text;
  v_phone text;
  v_address text;
  v_currency text;
  v_terms int;
  v_notes text;
  v_active boolean;
  v_k text;
  v_n bigint;
  v_cname text;
begin
  perform private.authorize(p_company_id, 'purchases.suppliers.manage');

  if p_supplier is null or jsonb_typeof(p_supplier) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'supplier', 'code', 'invalid')))::text;
  end if;

  -- ---------------------------------------------------------------- the row to change
  if coalesce(jsonb_typeof(p_supplier -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_supplier -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_supplier ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    select s.* into v_cur from public.suppliers s where s.company_id = p_company_id and s.id = v_id for update of s;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.name; v_phone := v_cur.phone; v_address := v_cur.address;
    v_currency := v_cur.currency; v_terms := v_cur.payment_terms_days; v_notes := v_cur.notes; v_active := v_cur.is_active;
  else
    v_new := true;
    v_currency := 'SDG'; v_active := true;
  end if;

  -- ---------------------------------------------------------------- fields
  for v_k in select k from jsonb_object_keys(p_supplier) k loop
    if v_k not in ('id', 'code', 'name', 'phone', 'address', 'currency', 'payment_terms_days', 'notes', 'is_active') then
      v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
    end if;
  end loop;
  if v_new or p_supplier ? 'name' then
    v_name := null;
    if jsonb_typeof(p_supplier -> 'name') = 'string' then v_name := btrim(p_supplier ->> 'name'); end if;
    if v_name is null or v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'code' and coalesce(jsonb_typeof(p_supplier -> 'code'), 'null') <> 'null' then
    v_code := null;
    if jsonb_typeof(p_supplier -> 'code') = 'string' then v_code := btrim(p_supplier ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'phone' then
    v_phone := null;
    if jsonb_typeof(p_supplier -> 'phone') = 'string' then
      v_phone := nullif(btrim(p_supplier ->> 'phone'), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_supplier -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'address' then
    v_address := null;
    if jsonb_typeof(p_supplier -> 'address') = 'string' then
      v_address := nullif(btrim(p_supplier ->> 'address'), '');
      if char_length(v_address) > 500 then v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_supplier -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'notes' then
    v_notes := null;
    if jsonb_typeof(p_supplier -> 'notes') = 'string' then
      v_notes := nullif(btrim(p_supplier ->> 'notes'), '');
      if char_length(v_notes) > 1000 then v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_supplier -> 'notes') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'currency' then
    if jsonb_typeof(p_supplier -> 'currency') = 'string' and (p_supplier ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_supplier ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'payment_terms_days' then
    v_terms := null;
    if jsonb_typeof(p_supplier -> 'payment_terms_days') = 'number' then
      if (p_supplier ->> 'payment_terms_days')::numeric = trunc((p_supplier ->> 'payment_terms_days')::numeric)
         and (p_supplier ->> 'payment_terms_days')::numeric between 0 and 3650 then
        v_terms := (p_supplier ->> 'payment_terms_days')::int;
      else
        v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_supplier -> 'payment_terms_days') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
    end if;
  end if;
  if p_supplier ? 'is_active' then
    if jsonb_typeof(p_supplier -> 'is_active') = 'boolean' then
      v_active := (p_supplier ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- the currency of a supplier with ledger lines is fixed (its balance is kept in that currency)
  if not v_new and v_currency <> v_cur.currency
     and exists (select 1 from public.journal_lines l
                  where l.company_id = p_company_id and l.party_type = 'supplier' and l.party_id = v_id) then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'currency', 'reason', 'has_entries')::text;
  end if;

  -- ---------------------------------------------------------------- code (new suppliers: the next S00001, serialized per company)
  if v_new or (p_supplier ? 'code' and coalesce(jsonb_typeof(p_supplier -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('supplier_code:' || p_company_id::text, 0));
  end if;
  if v_new and (not (p_supplier ? 'code') or jsonb_typeof(p_supplier -> 'code') = 'null') then
    select coalesce(max(substr(s.code, 2)::bigint), 0) + 1 into v_n
      from public.suppliers s where s.company_id = p_company_id and s.code ~* '^S[0-9]{1,15}$';
    v_code := 'S' || lpad(v_n::text, 5, '0');
  end if;
  if exists (select 1 from public.suppliers s where s.company_id = p_company_id and lower(s.code) = lower(v_code)
               and s.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- ---------------------------------------------------------------- write (the row trigger audits it)
  begin
    if v_new then
      insert into public.suppliers (company_id, code, name, phone, address, currency, payment_terms_days, notes, is_active, created_by, updated_by)
      values (p_company_id, v_code, v_name, v_phone, v_address, v_currency, v_terms, v_notes, v_active, auth.uid(), auth.uid())
      returning id into v_id;
    else
      update public.suppliers s
         set code = v_code, name = v_name, phone = v_phone, address = v_address, currency = v_currency, payment_terms_days = v_terms,
             notes = v_notes, is_active = v_active, updated_at = now(), updated_by = auth.uid()
       where s.company_id = p_company_id and s.id = v_id;
    end if;
  exception when unique_violation then
    -- fix round 1 (minor): the code index is the last word (the check above runs under the code lock, this covers any other writer)
    get stacked diagnostics v_cname = constraint_name;
    if v_cname is distinct from 'suppliers_company_code_uq' then
      raise;
    end if;
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end;
  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new);
end $$;

-- ================================================================ supplier_deactivate (decision C)
create or replace function public.supplier_deactivate(p_company_id uuid, p_supplier_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cur public.suppliers%rowtype;
begin
  perform private.authorize(p_company_id, 'purchases.suppliers.manage');
  select s.* into v_cur from public.suppliers s where s.company_id = p_company_id and s.id = p_supplier_id for update of s;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_cur.is_active then
    update public.suppliers s set is_active = false, updated_at = now(), updated_by = auth.uid()
     where s.company_id = p_company_id and s.id = p_supplier_id;
    perform private.audit_event(p_company_id, 'supplier_deactivate', 'suppliers', p_supplier_id, v_cur.code,
      jsonb_build_object('name', v_cur.name));
  end if;
  return jsonb_build_object('id', p_supplier_id, 'is_active', false);
end $$;

-- ================================================================ supplier_statement (decision D)
create or replace function public.supplier_statement(p_company_id uuid, p_supplier_id uuid, p_from date default null, p_to date default null)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_all boolean;
  v_s public.suppliers%rowtype;
  v_from date := coalesce(p_from, date '0001-01-01');
  v_to date;
  v_open numeric;
  v_dr numeric;
  v_cr numeric;
  v_rows jsonb;
  v_n int;
begin
  v_member := private.authorize(p_company_id, 'inventory.cost.view', null, false);
  if not (private.has_permission(p_company_id, 'purchases.suppliers.manage') or private.has_permission(p_company_id, 'purchases.invoice.post')
          or private.has_permission(p_company_id, 'purchases.order.create') or private.has_permission(p_company_id, 'purchases.payment.post')
          or private.has_permission(p_company_id, 'purchases.return.post')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'purchases.suppliers.manage')::text;
  end if;
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;

  select s.* into v_s from public.suppliers s where s.company_id = p_company_id and s.id = p_supplier_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_to := coalesce(p_to, (select (now() at time zone co.timezone)::date from public.companies co where co.id = p_company_id));
  if v_from > v_to then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'from', 'code', 'invalid')))::text;
  end if;

  with s as (
    select l.entry_date,
           case when v_s.currency = 'SDG' then l.debit when l.debit > 0 then l.amount_currency else 0 end as dr,
           case when v_s.currency = 'SDG' then l.credit when l.credit > 0 then l.amount_currency else 0 end as cr
      from public.journal_lines l
     where l.company_id = p_company_id and l.party_type = 'supplier' and l.party_id = p_supplier_id
       and (v_s.currency = 'SDG' or l.currency = 'USD')
       and (v_all or exists (select 1 from public.member_branches mb
                              where mb.company_id = l.company_id and mb.member_id = v_member and mb.branch_id = l.branch_id))
       and l.entry_date <= v_to)
  select coalesce(sum(s.cr - s.dr) filter (where s.entry_date < v_from), 0),
         coalesce(sum(s.dr) filter (where s.entry_date >= v_from), 0),
         coalesce(sum(s.cr) filter (where s.entry_date >= v_from), 0),
         count(*) filter (where s.entry_date >= v_from)
    into v_open, v_dr, v_cr, v_n
    from s;

  with s as (
    select l.entry_id, e.number, l.entry_date, l.line_no, e.source_type, e.description, l.memo, l.branch_id,
           case when v_s.currency = 'SDG' then l.debit when l.debit > 0 then l.amount_currency else 0 end as dr,
           case when v_s.currency = 'SDG' then l.credit when l.credit > 0 then l.amount_currency else 0 end as cr
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where l.company_id = p_company_id and l.party_type = 'supplier' and l.party_id = p_supplier_id
       and (v_s.currency = 'SDG' or l.currency = 'USD')
       and (v_all or exists (select 1 from public.member_branches mb
                              where mb.company_id = l.company_id and mb.member_id = v_member and mb.branch_id = l.branch_id))
       and l.entry_date >= v_from and l.entry_date <= v_to
     order by l.entry_date, e.number, l.line_no
     limit 2000),
  w as (select x.*, sum(x.cr - x.dr) over (order by x.entry_date, x.number, x.line_no) as run from s x)
  select coalesce(jsonb_agg(jsonb_build_object(
           'entry_id', w.entry_id, 'number', w.number, 'entry_date', w.entry_date, 'line_no', w.line_no,
           'source_type', w.source_type, 'description', w.description, 'memo', w.memo, 'branch_id', w.branch_id,
           'debit', w.dr, 'credit', w.cr, 'balance', v_open + w.run) order by w.entry_date, w.number, w.line_no), '[]'::jsonb)
    into v_rows
    from w;

  return jsonb_build_object(
    'supplier', jsonb_build_object('id', v_s.id, 'code', v_s.code, 'name', v_s.name, 'currency', v_s.currency),
    'from', p_from, 'to', v_to, 'currency', v_s.currency,
    'opening_balance', v_open, 'rows', v_rows,
    'totals', jsonb_build_object('debit', v_dr, 'credit', v_cr),
    'closing_balance', v_open + v_cr - v_dr,
    'truncated', v_n > 2000,
    'branch_scoped', not v_all);
end $$;

revoke execute on function public.supplier_upsert(uuid, jsonb), public.supplier_deactivate(uuid, uuid),
  public.supplier_statement(uuid, uuid, date, date) from public, anon;
grant execute on function public.supplier_upsert(uuid, jsonb), public.supplier_deactivate(uuid, uuid),
  public.supplier_statement(uuid, uuid, date, date) to authenticated;

-- ================================================================ supplier_opening_set (decision E; customer_opening_set A-F, H)
create or replace function public.supplier_opening_set(p_company_id uuid, p_opening jsonb)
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
  v_prev public.supplier_openings%rowtype;
  v_replayed boolean := false;
  v_sup public.suppliers%rowtype;
  v_sup_id uuid;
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
  v_result jsonb;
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

  -- ---------------------------------------------------------------- the opening lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));
  select * into v_prev from public.supplier_openings o where o.company_id = p_company_id and o.client_request_id = v_req;
  if found then
    perform private.authorize(p_company_id, 'accounting.opening', v_prev.branch_id);
    if v_prev.created_by is distinct from v_uid then
      raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
    end if;
    if v_prev.request_hash <> v_hash then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
    end if;
    v_id := v_prev.id;
    v_replayed := true;
  end if;

  if not v_replayed then
    -- ---------------------------------------------------------------- shape
    for v_k in select k from jsonb_object_keys(p_opening) k loop
      if v_k not in ('request_id', 'supplier_id', 'branch_id', 'lines') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;

    -- the supplier (locked as a payment will lock it)
    if coalesce(jsonb_typeof(p_opening -> 'supplier_id'), 'null') = 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'required');
    elsif jsonb_typeof(p_opening -> 'supplier_id') <> 'string' or (p_opening ->> 'supplier_id') !~ c_uuid then
      v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'invalid');
    else
      v_sup_id := (p_opening ->> 'supplier_id')::uuid;
      select * into v_sup from public.suppliers s where s.company_id = p_company_id and s.id = v_sup_id for no key update;
      if not found then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'not_found');
        v_sup_id := null;
      elsif not v_sup.is_active then
        v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'inactive');
      else
        select o.id into v_live from public.supplier_openings o
         where o.company_id = p_company_id and o.supplier_id = v_sup_id and o.status = 'posted';
        if v_live is not null then
          v_errors := v_errors || jsonb_build_object('field', 'supplier_id', 'code', 'already_opened', 'opening_id', v_live);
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
    end if;

    -- the date (the first day of the current fiscal year), needed by the due dates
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
          -- an advance paid to the supplier before Mizan (a debit opening): deferred, owner q1 (as O40)
          v_errors := v_errors || jsonb_build_object('line', v_i, 'field', 'amount', 'code', 'credit_not_supported');
        elsif jsonb_typeof(v_l -> 'amount') = 'number' and (v_l ->> 'amount')::numeric > 0 and (v_l ->> 'amount')::numeric < 1000000000000
           and (v_l ->> 'amount')::numeric = round((v_l ->> 'amount')::numeric, 2) then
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

    -- ---------------------------------------------------------------- the rate, then the entry: Cr ap (party = the supplier) / Dr 3214
    if v_sup.currency = 'USD' then
      v_rate := private.current_rate(p_company_id, 'USD', private.sales_rate_at(p_company_id, v_date));
    end if;
    for v_l in select e from jsonb_array_elements(v_rows) e order by (e ->> 'line_no')::int loop
      v_lines := v_lines || jsonb_build_array(
        jsonb_build_object('account_key', 'ap', 'branch_id', v_branch, 'credit', (v_l ->> 'amount')::numeric, 'currency', v_sup.currency,
                           'exchange_rate', v_rate, 'party_type', 'supplier', 'party_id', v_sup_id,
                           'memo', left('رصيد افتتاحي' || coalesce(' - ' || (v_l ->> 'reference'), ''), 500)));
      v_base := v_base + private.round_money((v_l ->> 'amount')::numeric * v_rate);
    end loop;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('account_key', 'opening_balance', 'branch_id', v_branch, 'debit', v_base,
                                                               'currency', 'SDG', 'memo', 'رصيد افتتاحي للمورد ' || v_sup.code));
    v_entry := private.post_journal(p_company_id, v_branch, v_date, 'supplier_opening', v_id, left('رصيد افتتاحي للمورد ' || v_sup.name, 500), v_lines);

    insert into public.supplier_openings (id, company_id, supplier_id, branch_id, entry_date, currency, amount, exchange_rate, amount_base, line_count,
                                          journal_entry_id, client_request_id, request_hash, created_by)
    values (v_id, p_company_id, v_sup_id, v_branch, v_date, v_sup.currency, v_sum, v_rate, v_base, v_i, v_entry, v_req, v_hash, v_uid);
    insert into public.supplier_opening_lines (company_id, opening_id, line_no, amount, due_date, reference)
    select p_company_id, v_id, (e ->> 'line_no')::int, (e ->> 'amount')::numeric, (e ->> 'due_date')::date, e ->> 'reference'
      from jsonb_array_elements(v_rows) e;
    perform private.audit_event(p_company_id, 'supplier_opening_set', 'supplier_openings', v_id, null,
      jsonb_build_object('supplier_id', v_sup_id, 'branch_id', v_branch, 'currency', v_sup.currency, 'amount', v_sum, 'exchange_rate', v_rate,
                         'lines', v_i, 'entry_id', v_entry, 'entry_date', v_date));
  end if;

  -- ---------------------------------------------------------------- the result (customer_opening_set's shape)
  select jsonb_build_object('id', o.id, 'status', o.status, 'supplier_id', o.supplier_id, 'branch_id', o.branch_id, 'entry_id', o.journal_entry_id,
           'entry_date', o.entry_date, 'currency', o.currency, 'amount', o.amount, 'exchange_rate', o.exchange_rate, 'amount_base', o.amount_base,
           'lines', (select coalesce(jsonb_agg(jsonb_build_object('line_no', l.line_no, 'amount', l.amount, 'due_date', l.due_date, 'reference', l.reference)
                                               order by l.line_no), '[]'::jsonb)
                       from public.supplier_opening_lines l where l.company_id = o.company_id and l.opening_id = o.id))
    into v_result
    from public.supplier_openings o where o.company_id = p_company_id and o.id = v_id;
  return case when v_replayed then v_result || jsonb_build_object('replayed', true) else v_result end;
end $$;
revoke execute on function public.supplier_opening_set(uuid, jsonb) from public, anon;
grant execute on function public.supplier_opening_set(uuid, jsonb) to authenticated;

-- ================================================================ supplier_opening_undo (decision E; customer_opening_undo G)
create or replace function public.supplier_opening_undo(p_company_id uuid, p_opening_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_reason text;
  v_o public.supplier_openings%rowtype;
  v_sup uuid;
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
  select o.supplier_id into v_sup from public.supplier_openings o where o.company_id = p_company_id and o.id = p_opening_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  perform 1 from public.suppliers s where s.company_id = p_company_id and s.id = v_sup for no key update;   -- payments of the supplier queue
  select * into v_o from public.supplier_openings o where o.company_id = p_company_id and o.id = p_opening_id for update;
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
  -- untouched only (decision E): nothing was paid or returned against the supplier (a debit in a posted, non-reversal entry)
  if exists (select 1 from public.journal_lines l
               join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
              where l.company_id = p_company_id and l.party_type = 'supplier' and l.party_id = v_sup and l.debit > 0
                and e.status = 'posted' and e.source_type <> 'reversal') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening_id', 'code', 'not_reversible', 'reason', 'paid')))::text;
  end if;

  v_entry := private.reverse_journal(p_company_id, v_o.journal_entry_id, v_o.entry_date, v_reason);
  update public.supplier_openings o
     set status = 'undone', undone_at = now(), undone_by = auth.uid(), undone_reason = v_reason, undo_entry_id = v_entry
   where o.company_id = p_company_id and o.id = v_o.id and o.status = 'posted';
  perform private.audit_event(p_company_id, 'supplier_opening_undo', 'supplier_openings', v_o.id, null,
    jsonb_build_object('supplier_id', v_o.supplier_id, 'reason', v_reason, 'entry_id', v_o.journal_entry_id, 'undo_entry_id', v_entry));
  return jsonb_build_object('id', v_o.id, 'status', 'undone', 'undo_entry_id', v_entry);
end $$;
revoke execute on function public.supplier_opening_undo(uuid, uuid, text) from public, anon;
grant execute on function public.supplier_opening_undo(uuid, uuid, text) to authenticated;

-- ================================================================ import_suppliers_validate (decision F)
create or replace function public.import_suppliers_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_max constant int := 1000;
  v_max_open constant int := 500;   -- fix round 1 (I1): rows carrying an opening (each posts a journal entry)
  v_nopen int;
  v_have jsonb;                     -- fix round 1 (I1): the company's existing suppliers' name|phone keys, built once
  v_member uuid;
  v_all boolean;
  v_mine uuid[];
  v_rows jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_k text;
  v_errs jsonb[] := '{}';
  v_prev jsonb[] := '{}';
  v_trunc boolean := false;
  v_row jsonb;
  v_i int := 0;
  v_txt text;
  v_name text;
  v_phone text;
  v_address text;
  v_notes text;
  v_cur text;
  v_terms int;
  v_tok text;
  v_b jsonb;
  v_bid uuid;
  v_bbad boolean;
  v_open numeric;
  v_obranch uuid;
  v_single uuid;
  v_nactive int;
  v_branches jsonb;
  v_usd boolean;
  v_seen jsonb := '{}'::jsonb;
  v_key text;
  v_n0 int;
  v_openings int := 0;
  v_valid boolean;
begin
  v_member := private.authorize(p_company_id, 'purchases.suppliers.manage', null, false);

  -- ---------------------------------------------------------------- shape (as import_customers_validate)
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' and (p_rows ? 'rows' or p_rows ? 'request_id' or p_rows ? 'file_name') then
    for v_k in select k from jsonb_object_keys(p_rows) k loop
      if v_k not in ('rows', 'request_id', 'file_name') then
        v_errors := v_errors || jsonb_build_object('field', v_k, 'code', 'unknown');
      end if;
    end loop;
    if coalesce(jsonb_typeof(p_rows -> 'request_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(p_rows -> 'request_id') <> 'string' then raise exception 'x'; end if;
        perform (p_rows ->> 'request_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
      end;
    end if;
    if coalesce(jsonb_typeof(p_rows -> 'file_name'), 'null') <> 'null'
       and (jsonb_typeof(p_rows -> 'file_name') <> 'string' or char_length(p_rows ->> 'file_name') > 200) then
      v_errors := v_errors || jsonb_build_object('field', 'file_name', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_errors) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED', detail = jsonb_build_object('errors', v_errors)::text;
    end if;
    v_rows := p_rows -> 'rows';
  end if;
  if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'invalid')))::text;
  elsif jsonb_array_length(v_rows) > v_max then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_rows', 'max', v_max)))::text;
  end if;

  -- a balance needs the opening right (asked before anything is read); at most v_max_open rows carry one (fix round 1, I1)
  select count(*)::int into v_nopen from jsonb_array_elements(v_rows) r
   where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'opening_balance') in ('string', 'number')
     and translate(private.trim_ws(r ->> 'opening_balance'), c_from, c_to) !~ '^0*(\.0*)?$';
  if v_nopen > 0 then
    perform private.authorize(p_company_id, 'accounting.opening', null, false);
  end if;
  if v_nopen > v_max_open then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'rows', 'code', 'too_many_openings', 'max', v_max_open)))::text;
  end if;

  -- ---------------------------------------------------------------- reference data: the caller's scope, the branches, the USD rate
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;
  v_mine := array(select mb.branch_id from public.member_branches mb where mb.company_id = p_company_id and mb.member_id = v_member order by mb.branch_id);
  select count(*)::int, (array_agg(b.id))[1] into v_nactive, v_single from public.branches b where b.company_id = p_company_id and b.is_active;
  select coalesce(jsonb_object_agg(x.k, jsonb_build_object('id', x.id, 'a', x.a, 'n', x.n)), '{}'::jsonb) into v_branches
    from (select y.k, (array_agg(y.id order by y.o, y.id))[1] as id, (array_agg(y.a order by y.o, y.id))[1] as a, count(distinct y.id) as n
            from (select lower(private.trim_ws(b.name_ar)) as k, b.id, b.is_active as a, 1 as o from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.code)), b.id, b.is_active, 2 from public.branches b where b.company_id = p_company_id
                  union all
                  select lower(private.trim_ws(b.name_en)), b.id, b.is_active, 3 from public.branches b where b.company_id = p_company_id and b.name_en is not null) y
           group by y.k) x;
  v_usd := exists (select 1 from public.exchange_rates x where x.company_id = p_company_id and x.currency = 'USD' and x.effective_at <= clock_timestamp());
  -- the duplicate key (fix round 1, I1, as import_customers 3670f0c): lower(trimmed name) | the phone's digits and + (spaces, dashes and brackets
  -- do not make another supplier); the existing suppliers' keys are read ONCE before the rows (no scan per row)
  select coalesce(jsonb_object_agg(x.k, true), '{}'::jsonb) into v_have
    from (select distinct lower(private.trim_ws(s.name)) || '|' || regexp_replace(coalesce(s.phone, ''), '[^0-9+]', '', 'g') as k
            from public.suppliers s where s.company_id = p_company_id) x;

  for v_row in select e from jsonb_array_elements(v_rows) e loop
    v_i := v_i + 1;
    if cardinality(v_errs) >= 500 then
      v_trunc := true;
      exit;
    end if;
    v_n0 := cardinality(v_errs);
    v_name := null; v_phone := null; v_address := null; v_notes := null; v_cur := 'SDG'; v_terms := null; v_bid := null; v_bbad := false;
    v_open := null; v_obranch := null;
    if jsonb_typeof(v_row) <> 'object' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'row', 'code', 'invalid'));
      continue;
    end if;
    for v_k in select k from jsonb_object_keys(v_row) k loop
      if v_k not in ('name', 'phone', 'address', 'currency', 'payment_terms_days', 'notes', 'opening_balance', 'branch') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'unknown'));
      elsif jsonb_typeof(v_row -> v_k) in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', v_k, 'code', 'invalid'));
      end if;
    end loop;

    -- name
    v_name := case when jsonb_typeof(v_row -> 'name') in ('string', 'number') then nullif(private.trim_ws(v_row ->> 'name'), '') end;
    if v_name is null then
      if coalesce(jsonb_typeof(v_row -> 'name'), 'null') not in ('boolean', 'array', 'object') then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'required'));
      end if;
    elsif char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'invalid'));
    end if;
    -- phone
    if jsonb_typeof(v_row -> 'phone') in ('string', 'number') then
      v_phone := nullif(translate(private.trim_ws(v_row ->> 'phone'), c_from, c_to), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'phone', 'code', 'invalid'));
        v_phone := null;
      end if;
    end if;
    -- address, notes
    if jsonb_typeof(v_row -> 'address') in ('string', 'number') then
      v_address := nullif(private.trim_ws(v_row ->> 'address'), '');
      if char_length(v_address) > 500 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'address', 'code', 'invalid'));
      end if;
    end if;
    if jsonb_typeof(v_row -> 'notes') in ('string', 'number') then
      v_notes := nullif(private.trim_ws(v_row ->> 'notes'), '');
      if char_length(v_notes) > 1000 then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'notes', 'code', 'invalid'));
      end if;
    end if;
    -- currency
    if jsonb_typeof(v_row -> 'currency') in ('string', 'number') then
      v_txt := nullif(upper(private.trim_ws(v_row ->> 'currency')), '');
      v_cur := case when v_txt is null or v_txt in ('SDG', 'جنيه') then 'SDG' when v_txt in ('USD', 'دولار') then 'USD' end;
      if v_cur is null then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'currency', 'code', 'invalid'));
        v_cur := 'SDG';
      end if;
    end if;
    -- payment_terms_days
    if jsonb_typeof(v_row -> 'payment_terms_days') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'payment_terms_days'), c_from, c_to), '');
      if v_txt is not null then
        if v_txt ~ '^[0-9]{1,4}(\.0*)?$' and v_txt::numeric <= 3650 then
          v_terms := v_txt::numeric::int;
        else
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'payment_terms_days', 'code', 'invalid'));
        end if;
      end if;
    end if;
    -- branch (of the opening balance)
    if jsonb_typeof(v_row -> 'branch') in ('string', 'number') then
      v_tok := private.trim_ws(v_row ->> 'branch');
      if v_tok <> '' then
        v_b := v_branches -> lower(v_tok);
        v_bbad := true;
        if v_b is null or (v_b ->> 'n')::int > 1 then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'not_found', 'value', v_tok));
        elsif not (v_b ->> 'a')::boolean then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'inactive', 'value', v_tok));
        elsif not v_all and not ((v_b ->> 'id')::uuid = any (v_mine)) then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'branch', 'code', 'out_of_scope', 'value', v_tok));
        else
          v_bbad := false;
          v_bid := (v_b ->> 'id')::uuid;
        end if;
      end if;
    end if;
    -- opening_balance (owner q1: no debit opening)
    if jsonb_typeof(v_row -> 'opening_balance') in ('string', 'number') then
      v_txt := nullif(translate(private.trim_ws(v_row ->> 'opening_balance'), c_from, c_to), '');
      if v_txt is null or v_txt ~ '^0*(\.0*)?$' then
        null;
      elsif v_txt ~ '^-' then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'credit_not_supported'));
      elsif v_txt ~ '^[0-9]{1,12}(\.[0-9]+)?$' and v_txt::numeric < 1000000000000 and v_txt::numeric = round(v_txt::numeric, 2) then
        v_open := v_txt::numeric;
        v_obranch := coalesce(v_bid, case when not v_all and cardinality(v_mine) = 1 then v_mine[1] end, case when v_nactive = 1 then v_single end);
        if v_obranch is null and not v_bbad then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'branch_required'));
        end if;
        if v_cur = 'USD' and not v_usd then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'no_exchange_rate'));
        end if;
      else
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'opening_balance', 'code', 'invalid'));
      end if;
    end if;
    -- the same supplier twice in the file, or already in the company
    if v_name is not null then
      v_key := lower(v_name) || '|' || regexp_replace(coalesce(v_phone, ''), '[^0-9+]', '', 'g');
      if v_seen ? v_key then
        v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'duplicate_row', 'value', (v_seen ->> v_key)::int));
      else
        v_seen := v_seen || jsonb_build_object(v_key, v_i);
        if v_have ? v_key then
          v_errs := array_append(v_errs, jsonb_build_object('row', v_i, 'field', 'name', 'code', 'duplicate'));
        end if;
      end if;
    end if;
    if cardinality(v_errs) = v_n0 then
      v_prev := array_append(v_prev, jsonb_build_object('row', v_i, 'name', v_name, 'phone', v_phone, 'address', v_address, 'currency', v_cur,
        'payment_terms_days', v_terms, 'notes', v_notes, 'opening_balance', v_open, 'opening_branch_id', v_obranch));
      if v_open is not null then v_openings := v_openings + 1; end if;
    end if;
  end loop;

  select coalesce(jsonb_agg(t.e order by (t.e ->> 'row')::int, t.o), '[]'::jsonb) into v_errors from unnest(v_errs) with ordinality t(e, o);
  if jsonb_array_length(v_errors) > 500 then
    v_trunc := true;
    select jsonb_agg(t.e order by t.n) into v_errors from (select e, n from jsonb_array_elements(v_errors) with ordinality x(e, n) where n <= 500) t;
  end if;
  v_valid := jsonb_array_length(v_errors) = 0 and not v_trunc;
  return jsonb_build_object('valid', v_valid, 'errors', v_errors, 'truncated', v_trunc, 'rows', jsonb_array_length(v_rows),
    'suppliers', case when v_valid then cardinality(v_prev) else 0 end, 'openings', case when v_valid then v_openings else 0 end,
    'preview', case when v_valid then to_jsonb(v_prev) else '[]'::jsonb end, 'warnings', '[]'::jsonb);
end $$;
revoke execute on function public.import_suppliers_validate(uuid, jsonb) from public, anon;
grant execute on function public.import_suppliers_validate(uuid, jsonb) to authenticated;

-- ================================================================ import_suppliers_apply (decision F)
create or replace function public.import_suppliers_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  c_from constant text := '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫';
  c_to constant text := '01234567890123456789.';
  v_rows jsonb;
  v_req uuid;
  v_file text;
  v_md5 text;
  v_prev public.import_jobs%rowtype;
  v_val jsonb;
  v_job uuid := gen_random_uuid();
  v_p jsonb;
  v_s jsonb;
  v_sup uuid;
  v_n int := 0;
  v_open int := 0;
  v_next bigint;           -- fix round 1 (I1): the next S00001 code, read once (supplier_upsert would scan every code per row)
  v_state text;
  v_msg text;
  v_det text;
  v_detail jsonb;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'purchases.suppliers.manage');
  -- the shape is judged by validate below; read here only what the replay needs
  if jsonb_typeof(p_rows) = 'array' then
    v_rows := p_rows;
  elsif jsonb_typeof(p_rows) = 'object' then
    v_rows := p_rows -> 'rows';
    begin
      v_req := case when jsonb_typeof(p_rows -> 'request_id') = 'string' then (p_rows ->> 'request_id')::uuid end;
    exception when others then
      v_req := null;
    end;
    v_file := case when jsonb_typeof(p_rows -> 'file_name') = 'string' and char_length(p_rows ->> 'file_name') <= 200
                   then nullif(private.trim_ws(p_rows ->> 'file_name'), '') end;
  end if;
  -- a balance needs the opening right, as a write (before the replay, so a replay never shows what the caller may not create)
  if jsonb_typeof(v_rows) = 'array'
     and exists (select 1 from jsonb_array_elements(v_rows) r
                  where jsonb_typeof(r) = 'object' and jsonb_typeof(r -> 'opening_balance') in ('string', 'number')
                    and translate(private.trim_ws(r ->> 'opening_balance'), c_from, c_to) !~ '^0*(\.0*)?$') then
    perform private.authorize(p_company_id, 'accounting.opening');
  end if;

  -- ---------------------------------------------------------------- the import lock, then the replay
  perform pg_advisory_xact_lock(hashtextextended('import_suppliers:' || p_company_id::text, 0));
  if v_req is not null and jsonb_typeof(v_rows) = 'array' then
    v_md5 := md5(v_rows::text);
    select * into v_prev from public.import_jobs j where j.company_id = p_company_id and j.kind = 'suppliers' and j.client_request_id = v_req;
    if found then
      if v_prev.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'request_id')::text;
      end if;
      if v_prev.rows_hash <> v_md5 or v_prev.row_count <> jsonb_array_length(v_rows) then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'request_id', 'code', 'conflict')))::text;
      end if;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;
  end if;
  perform private.hit('c:' || p_company_id::text || ':import_suppliers_apply', 10, 3600);

  -- ---------------------------------------------------------------- the rows (validate: the shape, every row rule)
  v_val := public.import_suppliers_validate(p_company_id, p_rows);
  if not (v_val ->> 'valid')::boolean then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_val -> 'errors', 'truncated', (v_val ->> 'truncated')::boolean)::text;
  end if;
  v_md5 := md5(v_rows::text);

  -- ---------------------------------------------------------------- write: each row through supplier_upsert, its balance through supplier_opening_set
  -- the codes: supplier_upsert's own rule (the next S00001 under the lock 'supplier_code:<company>'), read once here and passed explicitly,
  -- so supplier_upsert only probes each code's uniqueness (the code index) instead of scanning every code per row
  perform pg_advisory_xact_lock(hashtextextended('supplier_code:' || p_company_id::text, 0));
  select coalesce(max(substr(s.code, 2)::bigint), 0) into v_next
    from public.suppliers s where s.company_id = p_company_id and s.code ~* '^S[0-9]{1,15}$';
  for v_p in select e from jsonb_array_elements(v_val -> 'preview') e order by (e ->> 'row')::int loop
    begin
      v_next := v_next + 1;
      v_s := public.supplier_upsert(p_company_id, jsonb_strip_nulls(jsonb_build_object('code', 'S' || lpad(v_next::text, 5, '0'),
               'name', v_p -> 'name', 'phone', v_p -> 'phone',
               'address', v_p -> 'address', 'currency', v_p -> 'currency', 'payment_terms_days', v_p -> 'payment_terms_days',
               'notes', v_p -> 'notes')));
      v_sup := (v_s ->> 'id')::uuid;
      v_n := v_n + 1;
      if coalesce(jsonb_typeof(v_p -> 'opening_balance'), 'null') <> 'null' then
        perform public.supplier_opening_set(p_company_id, jsonb_build_object(
          'request_id', md5(v_job::text || ':' || (v_p ->> 'row'))::uuid, 'supplier_id', v_sup, 'branch_id', v_p -> 'opening_branch_id',
          'lines', jsonb_build_array(jsonb_build_object('amount', v_p -> 'opening_balance'))));
        v_open := v_open + 1;
      end if;
    exception when others then
      -- the row's own refusal, with its row number; the whole import rolls back
      get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text, v_det = pg_exception_detail;
      if v_state <> 'P0001' then
        -- fix round 1 (minor, as import_customers m5): any other error keeps its SQLSTATE (a serialization failure stays retryable) and names its row
        raise exception using errcode = v_state, message = v_msg,
          detail = jsonb_build_object('row', (v_p ->> 'row')::int, 'detail', nullif(v_det, ''))::text;
      end if;
      begin
        v_detail := coalesce(nullif(v_det, '')::jsonb, '{}'::jsonb);
        if jsonb_typeof(v_detail) <> 'object' then v_detail := jsonb_build_object('detail', v_detail); end if;
      exception when others then
        v_detail := jsonb_build_object('detail', v_det);
      end;
      raise exception using errcode = 'P0001', message = v_msg, detail = (v_detail || jsonb_build_object('row', (v_p ->> 'row')::int))::text;
    end;
  end loop;

  v_result := jsonb_build_object('id', v_job, 'status', 'applied', 'rows', jsonb_array_length(v_rows), 'suppliers', v_n, 'openings', v_open,
                                 'warnings', '[]'::jsonb);
  insert into public.import_jobs (id, company_id, kind, file_name, status, row_count, rows_hash, client_request_id, errors, result, created_by)
  values (v_job, p_company_id, 'suppliers', v_file, 'applied', jsonb_array_length(v_rows), v_md5, v_req, '[]'::jsonb, v_result, auth.uid());
  perform private.audit_event(p_company_id, 'import_suppliers_apply', 'import_jobs', v_job, null,
    jsonb_build_object('rows', jsonb_array_length(v_rows), 'suppliers', v_n, 'openings', v_open));
  return v_result;
end $$;
revoke execute on function public.import_suppliers_apply(uuid, jsonb) from public, anon;
grant execute on function public.import_suppliers_apply(uuid, jsonb) to authenticated;
