-- T004 Task 1: customers and credit checks (PRD 04 §2, TRD 02 §3 / database.md §4, TRD 03 §6 and §11).
-- Adds customers, customer_branches and the RPCs customer_upsert, customer_deactivate, customer_statement, plus the private
-- helpers private.customer_balance and private.check_credit (called by the sales posting RPCs of the next tasks).
-- Re-defines onboarding_create_company (same signature) so a new company gets the cash customer «عميل نقدي»
-- (is_cash_customer = true), and BACKFILLS one cash customer into every existing company (marked block at the end of this file,
-- idempotent; CI job db-upgrade runs that block again and asserts the result).
-- Decisions:
--  A. Both tables carry company_id, composite foreign keys, an index on every foreign key, RLS enabled and forced, the audit trigger,
--     a select-only grant to `authenticated` and no write grant (writes only through the RPCs below).
--  B. Reads. customers: a member of the company sees a customer when it is open to all branches (`all_branches`) or when at least one
--     of its customer_branches rows is on a branch the member covers (`private.can_access_branch`, true for every branch of an
--     all-branches member). customer_branches is visible per branch with the same helper, so the customers policy needs no helper of
--     its own and no recursion arises. `customer_branches` empty = all branches: customer_upsert keeps `all_branches` equal to
--     "no restriction rows". The membership read (no extra permission) lets the POS look customers up; balances are NOT on these
--     tables, they come from journal_lines through private.customer_balance / customer_statement.
--  C. customer_upsert / customer_deactivate: `sales.customers.manage` (write). A branch-limited member only touches customers he can
--     see (otherwise NOT_FOUND). His new customers are restricted to branches inside his scope (default: his whole scope). On an update
--     he adds / removes only branches inside his scope, rows of other branches are kept; he cannot narrow a company-wide customer nor
--     remove the last restriction; credit_limit, payment_terms_days, price_list_id and currency change only on customers whose allowed branches
--     are all inside his scope (all refusals: BRANCH_OUT_OF_SCOPE).
--  D. The cash customer: one per company (partial unique index), always all branches, SDG, no credit limit, never deactivated
--     (IN_USE {reason:'cash_customer'}); its name and phone may be edited.
--  E. Balance in the customer's own currency, from journal_lines with party_type = 'customer': an SDG customer sums debit - credit; a
--     USD customer sums the signed amount_currency of its USD lines (the SDG adjustment lines a receipt writes to settle a rate
--     difference are base-only and are left out).
--  F. check_credit = {ok, limit, balance, overdue}. ok = limit not exceeded (balance + new amount > limit) and not overdue; the cash
--     customer is always ok. `overdue` is computed from the ledger because sales_invoices does not exist yet (Task 2): the part of the
--     balance older than payment_terms_days, payments taken oldest-first (FIFO): overdue = balance > sum of the debits dated within the
--     last payment_terms_days. Task 2 may refine the body (invoice due dates / allocations) without changing the signature.
--     p_new_amount is in the customer's currency. The function does not lock: the posting RPC must lock the customer row FOR UPDATE
--     before calling it (two concurrent invoices must not both pass the limit).
--  G. customer_statement(p_company_id, p_customer_id, p_from, p_to): a STABLE read (`sales.customers.view`): opening balance, the
--     customer's ledger lines of the range with the running balance, totals and closing balance, in the customer's currency. A
--     branch-limited member sees the lines of his branches only (flagged `branch_scoped`). At most 2000 rows (`truncated`).
-- Permissions sales.customers.manage / sales.customers.view are already seeded (20261125110915); the role matrix is unchanged.

-- ================================================================ customers
create table public.customers (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete restrict,
  code               text not null check (btrim(code) <> '' and char_length(code) <= 30 and code !~ '[[:space:]]'),
  name               text not null check (btrim(name) <> '' and char_length(name) <= 200),
  phone              text check (phone is null or phone ~ '^[+0-9][0-9 ()+-]{3,29}$'),
  address            text check (address is null or char_length(address) <= 500),
  price_list_id      uuid,
  currency           text not null default 'SDG' check (currency in ('SDG', 'USD')),
  credit_limit       numeric(20, 4) check (credit_limit is null or credit_limit >= 0),
  payment_terms_days int check (payment_terms_days is null or payment_terms_days between 0 and 3650),
  all_branches       boolean not null default true,
  is_cash_customer   boolean not null default false,
  is_active          boolean not null default true,
  notes              text check (notes is null or char_length(notes) <= 1000),
  created_at         timestamptz not null default now(),
  created_by         uuid,
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  unique (company_id, id),
  foreign key (company_id, price_list_id) references public.price_lists (company_id, id) on delete restrict,
  -- the cash customer is open to every branch, in SDG, without a limit
  check (not is_cash_customer or (all_branches and currency = 'SDG' and credit_limit is null))
);
create unique index customers_company_code_uq on public.customers (company_id, lower(code));
create unique index customers_one_cash_uq on public.customers (company_id) where is_cash_customer;
create index customers_price_list_idx on public.customers (company_id, price_list_id);
create index customers_phone_idx on public.customers (company_id, phone) where phone is not null;
-- search by name (pg_trgm, same as the item catalog)
create index customers_name_trgm_idx on public.customers using gin (name extensions.gin_trgm_ops);

-- ================================================================ customer_branches (empty set = all branches)
create table public.customer_branches (
  company_id  uuid not null,
  customer_id uuid not null,
  branch_id   uuid not null,
  created_at  timestamptz not null default now(),
  created_by  uuid,
  primary key (company_id, customer_id, branch_id),
  foreign key (company_id, customer_id) references public.customers (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict
);
create index customer_branches_branch_idx on public.customer_branches (company_id, branch_id);

-- ================================================================ RLS, grants, audit
alter table public.customers enable row level security;
alter table public.customers force row level security;
alter table public.customer_branches enable row level security;
alter table public.customer_branches force row level security;
revoke all on public.customers, public.customer_branches from public, anon, authenticated;
grant select on public.customers, public.customer_branches to authenticated;

create policy customer_branches_select on public.customer_branches for select to authenticated
  using ((select private.can_access_branch(company_id, branch_id)));
-- visible = a member of the company AND (open to all branches OR one of its restriction rows is on a branch the member covers;
-- the subquery runs under the customer_branches policy above, i.e. it only sees the member's own branches)
create policy customers_select on public.customers for select to authenticated
  using ((select private.is_member(company_id))
         and (all_branches
              or exists (select 1 from public.customer_branches cb
                          where cb.company_id = customers.company_id and cb.customer_id = customers.id)));

create trigger audit_customers after insert or update or delete on public.customers
  for each row execute function private.audit_trigger();
create trigger audit_customer_branches after insert or update or delete on public.customer_branches
  for each row execute function private.audit_trigger();

-- ================================================================ private.customer_balance
-- What the customer owes, in the customer's own currency (negative = a credit balance). See decision E.
create or replace function private.customer_balance(p_company uuid, p_customer uuid)
returns numeric
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_cur text;
  v_bal numeric;
begin
  select c.currency into v_cur from public.customers c where c.company_id = p_company and c.id = p_customer;
  if v_cur is null then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  select coalesce(sum(case when v_cur = 'SDG' then l.debit - l.credit
                           when l.currency = 'USD' then case when l.debit > 0 then l.amount_currency else - l.amount_currency end
                           else 0 end), 0)
    into v_bal
    from public.journal_lines l
   where l.company_id = p_company and l.party_type = 'customer' and l.party_id = p_customer;
  return v_bal;
end $$;

-- ================================================================ private.check_credit
-- {ok, limit, balance, overdue}; see decision F. p_new_amount (>= 0) is what the document adds, in the customer's currency.
create or replace function private.check_credit(p_company uuid, p_customer uuid, p_new_amount numeric)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_c public.customers%rowtype;
  v_bal numeric;
  v_recent numeric;
  v_today date;
  v_over boolean := false;
begin
  if p_new_amount is null or p_new_amount < 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'amount', 'code', 'invalid')))::text;
  end if;
  select * into v_c from public.customers c where c.company_id = p_company and c.id = p_customer;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_bal := private.customer_balance(p_company, p_customer);
  if v_c.is_cash_customer then
    return jsonb_build_object('ok', true, 'limit', null, 'balance', v_bal, 'overdue', false);
  end if;

  -- overdue (decision F): the balance that payments (oldest first) did not clear and that is older than the payment terms
  if v_c.payment_terms_days is not null and v_bal > 0 then
    select (now() at time zone co.timezone)::date into v_today from public.companies co where co.id = p_company;
    select coalesce(sum(case when v_c.currency = 'SDG' then l.debit
                             when l.currency = 'USD' and l.debit > 0 then l.amount_currency
                             else 0 end), 0)
      into v_recent
      from public.journal_lines l
     where l.company_id = p_company and l.party_type = 'customer' and l.party_id = p_customer
       and l.entry_date >= v_today - v_c.payment_terms_days;
    v_over := v_bal > v_recent;
  end if;

  return jsonb_build_object(
    'ok', not v_over and (v_c.credit_limit is null or v_bal + p_new_amount <= v_c.credit_limit),
    'limit', v_c.credit_limit, 'balance', v_bal, 'overdue', v_over);
end $$;

revoke execute on function private.customer_balance(uuid, uuid), private.check_credit(uuid, uuid, numeric)
  from public, anon, authenticated;

-- ================================================================ customer_upsert
-- p_customer: {id?, code?, name, phone?, address?, price_list_id?, currency ('SDG'|'USD'), credit_limit?, payment_terms_days?,
--   branch_ids? [uuid] (empty or absent on create = all branches), notes?, is_active?}.
-- Create: name required; code defaults to the next C00001 of the company. Update (id): only the keys present change, a json null clears a
-- nullable field; `branch_ids` (when present) is the complete restriction set ([] = all branches). The cash customer's flag cannot be
-- set or cleared here. Returns {id, code, created}.
-- Errors: VALIDATION_FAILED {errors:[{field, code}]}, DUPLICATE {field:'code'}, NOT_FOUND, BRANCH_OUT_OF_SCOPE,
-- IN_USE {field:'currency', reason:'has_entries'} (the currency of a customer with ledger lines is fixed),
-- IN_USE {field, reason:'cash_customer'} (the cash customer's code / currency / limit / branches / active flag).
create or replace function public.customer_upsert(p_company_id uuid, p_customer jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_all boolean;
  v_errors jsonb := '[]'::jsonb;
  v_id uuid;
  v_new boolean;
  v_cur public.customers%rowtype;
  v_code text;
  v_name text;
  v_phone text;
  v_address text;
  v_pl uuid;
  v_currency text;
  v_limit numeric;
  v_terms int;
  v_notes text;
  v_active boolean;
  v_branches uuid[] := '{}';
  v_set_branches boolean := false;
  v_b uuid;
  v_n bigint;
  v_el jsonb;
  v_foreign uuid[] := '{}';
begin
  v_member := private.authorize(p_company_id, 'sales.customers.manage');
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;

  if p_customer is null or jsonb_typeof(p_customer) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'customer', 'code', 'invalid')))::text;
  end if;

  -- ---------------------------------------------------------------- the row to change
  if coalesce(jsonb_typeof(p_customer -> 'id'), 'null') <> 'null' then
    begin
      if jsonb_typeof(p_customer -> 'id') <> 'string' then raise exception 'x'; end if;
      v_id := (p_customer ->> 'id')::uuid;
    exception when others then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', 'id', 'code', 'invalid')))::text;
    end;
    -- a branch-limited member sees (and so changes) only the customers open to him (decision C)
    select c.* into v_cur
      from public.customers c
     where c.company_id = p_company_id and c.id = v_id
       and (v_all or c.all_branches
            or exists (select 1 from public.customer_branches cb
                         join public.member_branches mb on mb.company_id = cb.company_id and mb.branch_id = cb.branch_id
                        where cb.company_id = c.company_id and cb.customer_id = c.id and mb.member_id = v_member))
       for update of c;
    if not found then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    end if;
    v_new := false;
    v_code := v_cur.code; v_name := v_cur.name; v_phone := v_cur.phone; v_address := v_cur.address; v_pl := v_cur.price_list_id;
    v_currency := v_cur.currency; v_limit := v_cur.credit_limit; v_terms := v_cur.payment_terms_days; v_notes := v_cur.notes;
    v_active := v_cur.is_active;
  else
    v_new := true;
    v_currency := 'SDG'; v_active := true;
  end if;

  -- ---------------------------------------------------------------- fields
  if v_new or p_customer ? 'name' then
    v_name := null;
    if jsonb_typeof(p_customer -> 'name') = 'string' then v_name := btrim(p_customer ->> 'name'); end if;
    if v_name is null or v_name = '' or char_length(v_name) > 200 or v_name ~ '[\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'code' and coalesce(jsonb_typeof(p_customer -> 'code'), 'null') <> 'null' then
    v_code := null;
    if jsonb_typeof(p_customer -> 'code') = 'string' then v_code := btrim(p_customer ->> 'code'); end if;
    if v_code is null or v_code = '' or char_length(v_code) > 30 or v_code ~ '[[:space:]\u0001-\u001f\u007f]' then
      v_errors := v_errors || jsonb_build_object('field', 'code', 'code', 'invalid');
    elsif not v_new and v_cur.is_cash_customer and v_code <> v_cur.code then
      raise exception using errcode = 'P0001', message = 'IN_USE',
        detail = jsonb_build_object('field', 'code', 'reason', 'cash_customer')::text;
    end if;
  end if;
  if p_customer ? 'phone' then
    v_phone := null;
    if jsonb_typeof(p_customer -> 'phone') = 'string' then
      v_phone := nullif(btrim(p_customer ->> 'phone'), '');
      if v_phone is not null and v_phone !~ '^[+0-9][0-9 ()+-]{3,29}$' then
        v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_customer -> 'phone') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'phone', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'address' then
    v_address := null;
    if jsonb_typeof(p_customer -> 'address') = 'string' then
      v_address := nullif(btrim(p_customer ->> 'address'), '');
      if char_length(v_address) > 500 then v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_customer -> 'address') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'address', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'notes' then
    v_notes := null;
    if jsonb_typeof(p_customer -> 'notes') = 'string' then
      v_notes := nullif(btrim(p_customer ->> 'notes'), '');
      if char_length(v_notes) > 1000 then v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid'); end if;
    elsif jsonb_typeof(p_customer -> 'notes') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'notes', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'price_list_id' then
    v_pl := null;
    if jsonb_typeof(p_customer -> 'price_list_id') = 'string' then
      begin
        v_pl := (p_customer ->> 'price_list_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
      end;
      if v_pl is not null and not exists (select 1 from public.price_lists l where l.company_id = p_company_id and l.id = v_pl) then
        v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'not_found');
      end if;
    elsif jsonb_typeof(p_customer -> 'price_list_id') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'price_list_id', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'currency' then
    if jsonb_typeof(p_customer -> 'currency') = 'string' and (p_customer ->> 'currency') in ('SDG', 'USD') then
      v_currency := p_customer ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'credit_limit' then
    v_limit := null;
    if jsonb_typeof(p_customer -> 'credit_limit') = 'number' then
      -- >= 0, < 1e16, at most 2 decimals for SDG and 4 for USD (the precision of the ledger)
      if (p_customer ->> 'credit_limit')::numeric >= 0 and (p_customer ->> 'credit_limit')::numeric < 10000000000000000
         and (p_customer ->> 'credit_limit')::numeric = round((p_customer ->> 'credit_limit')::numeric, case when v_currency = 'USD' then 4 else 2 end) then
        v_limit := (p_customer ->> 'credit_limit')::numeric;
      else
        v_errors := v_errors || jsonb_build_object('field', 'credit_limit', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_customer -> 'credit_limit') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'credit_limit', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'payment_terms_days' then
    v_terms := null;
    if jsonb_typeof(p_customer -> 'payment_terms_days') = 'number' then
      if (p_customer ->> 'payment_terms_days')::numeric = trunc((p_customer ->> 'payment_terms_days')::numeric)
         and (p_customer ->> 'payment_terms_days')::numeric between 0 and 3650 then
        v_terms := (p_customer ->> 'payment_terms_days')::int;
      else
        v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
      end if;
    elsif jsonb_typeof(p_customer -> 'payment_terms_days') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'payment_terms_days', 'code', 'invalid');
    end if;
  end if;
  if p_customer ? 'is_active' then
    if jsonb_typeof(p_customer -> 'is_active') = 'boolean' then
      v_active := (p_customer ->> 'is_active')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'is_active', 'code', 'invalid');
    end if;
  end if;
  -- the restriction set: an array of distinct branch ids; [] / null = all branches
  if p_customer ? 'branch_ids' then
    v_set_branches := true;
    if jsonb_typeof(p_customer -> 'branch_ids') = 'array' then
      for v_el in select e from jsonb_array_elements(p_customer -> 'branch_ids') e loop
        begin
          if jsonb_typeof(v_el) <> 'string' then raise exception 'x'; end if;
          v_b := (v_el #>> '{}')::uuid;
          if v_b = any (v_branches) then raise exception 'x'; end if;
          v_branches := v_branches || v_b;
        exception when others then
          v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
          exit;
        end;
      end loop;
    elsif jsonb_typeof(p_customer -> 'branch_ids') <> 'null' then
      v_errors := v_errors || jsonb_build_object('field', 'branch_ids', 'code', 'invalid');
    end if;
  elsif v_new then
    v_set_branches := true;
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- every branch must belong to the company and to the caller's scope (BRANCH_OUT_OF_SCOPE)
  foreach v_b in array v_branches loop
    perform private.authorize(p_company_id, 'sales.customers.manage', v_b);
  end loop;

  -- a branch-limited caller (decision C): a new customer defaults to his own scope; on an update he adds / removes only branches inside
  -- his scope (rows of other branches are kept untouched), cannot narrow a company-wide customer, cannot remove the last restriction,
  -- and changes credit terms only on customers whose allowed branches are all inside his scope. Refusals: BRANCH_OUT_OF_SCOPE.
  if not v_all then
    if v_new and cardinality(v_branches) = 0 then
      v_branches := array(select mb.branch_id from public.member_branches mb
                           where mb.company_id = p_company_id and mb.member_id = v_member order by mb.branch_id);
      v_set_branches := true;
    end if;
    if cardinality(v_branches) = 0 and v_new then
      raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
    end if;
    if not v_new then
      v_foreign := array(select cb.branch_id from public.customer_branches cb
                          where cb.company_id = p_company_id and cb.customer_id = v_id
                            and not exists (select 1 from public.member_branches mb
                                             where mb.company_id = cb.company_id and mb.member_id = v_member and mb.branch_id = cb.branch_id));
      if v_set_branches then
        if v_cur.all_branches and cardinality(v_branches) > 0 then
          raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';     -- narrowing a company-wide customer
        end if;
        if not v_cur.all_branches and cardinality(v_foreign) = 0 and cardinality(v_branches) = 0 then
          raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';     -- removing the last restriction
        end if;
        if v_cur.all_branches then v_set_branches := false; end if;                      -- [] on a company-wide customer: nothing to do
      end if;
      if (v_limit is distinct from v_cur.credit_limit or v_terms is distinct from v_cur.payment_terms_days
          or v_pl is distinct from v_cur.price_list_id or v_currency is distinct from v_cur.currency)
         and (v_cur.all_branches or cardinality(v_foreign) > 0) then
        raise exception using errcode = 'P0001', message = 'BRANCH_OUT_OF_SCOPE';
      end if;
    end if;
  end if;

  -- ---------------------------------------------------------------- rules of existing customers
  if not v_new then
    if v_cur.is_cash_customer then
      if v_currency <> 'SDG' then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'currency', 'reason', 'cash_customer')::text;
      end if;
      if v_limit is not null then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'credit_limit', 'reason', 'cash_customer')::text;
      end if;
      if v_set_branches and cardinality(v_branches) > 0 then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'branch_ids', 'reason', 'cash_customer')::text;
      end if;
      if not v_active then
        raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'is_active', 'reason', 'cash_customer')::text;
      end if;
    end if;
    -- the currency of a customer with ledger lines is fixed (its balance is kept in that currency)
    if v_currency <> v_cur.currency
       and exists (select 1 from public.journal_lines l
                    where l.company_id = p_company_id and l.party_type = 'customer' and l.party_id = v_id) then
      raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('field', 'currency', 'reason', 'has_entries')::text;
    end if;
  end if;

  -- ---------------------------------------------------------------- code (new customers: the next C00001, serialized per company)
  if v_new or (p_customer ? 'code' and coalesce(jsonb_typeof(p_customer -> 'code'), 'null') <> 'null') then
    perform pg_advisory_xact_lock(hashtextextended('customer_code:' || p_company_id::text, 0));
  end if;
  if v_new and (not (p_customer ? 'code') or jsonb_typeof(p_customer -> 'code') = 'null') then
    select coalesce(max(substr(c.code, 2)::bigint), 0) + 1 into v_n
      from public.customers c where c.company_id = p_company_id and c.code ~* '^C[0-9]{1,15}$';
    v_code := 'C' || lpad(v_n::text, 5, '0');
  end if;
  if exists (select 1 from public.customers c where c.company_id = p_company_id and lower(c.code) = lower(v_code)
               and c.id is distinct from v_id) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'code')::text;
  end if;

  -- ---------------------------------------------------------------- write
  if v_new then
    insert into public.customers (company_id, code, name, phone, address, price_list_id, currency, credit_limit, payment_terms_days,
                                  all_branches, is_cash_customer, is_active, notes, created_by, updated_by)
    values (p_company_id, v_code, v_name, v_phone, v_address, v_pl, v_currency, v_limit, v_terms,
            cardinality(v_branches) = 0, false, v_active, v_notes, auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.customers c
       set code = v_code, name = v_name, phone = v_phone, address = v_address, price_list_id = v_pl, currency = v_currency,
           credit_limit = v_limit, payment_terms_days = v_terms, notes = v_notes, is_active = v_active,
           all_branches = case when v_set_branches then cardinality(v_branches) + cardinality(v_foreign) = 0 else c.all_branches end,
           updated_at = now(), updated_by = auth.uid()
     where c.company_id = p_company_id and c.id = v_id;
  end if;
  if v_set_branches then
    -- a limited caller replaces only the rows inside his scope (v_foreign are the rows of other branches, kept)
    delete from public.customer_branches cb
     where cb.company_id = p_company_id and cb.customer_id = v_id and not (cb.branch_id = any (v_branches))
       and not (cb.branch_id = any (v_foreign));
    insert into public.customer_branches (company_id, customer_id, branch_id, created_by)
    select p_company_id, v_id, b, auth.uid() from unnest(v_branches) b
    on conflict do nothing;
  end if;

  return jsonb_build_object('id', v_id, 'code', v_code, 'created', v_new);
end $$;

-- ================================================================ customer_deactivate
-- A deactivated customer cannot be sold to (Task 2); its ledger and statement stay. customer_upsert {id, is_active: true} reactivates.
-- Already inactive: no change. The cash customer cannot be deactivated (IN_USE {reason:'cash_customer'}). Returns {id, is_active:false}.
create or replace function public.customer_deactivate(p_company_id uuid, p_customer_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_all boolean;
  v_cur public.customers%rowtype;
begin
  v_member := private.authorize(p_company_id, 'sales.customers.manage');
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;

  select c.* into v_cur
    from public.customers c
   where c.company_id = p_company_id and c.id = p_customer_id
     and (v_all or c.all_branches
          or exists (select 1 from public.customer_branches cb
                       join public.member_branches mb on mb.company_id = cb.company_id and mb.branch_id = cb.branch_id
                      where cb.company_id = c.company_id and cb.customer_id = c.id and mb.member_id = v_member))
     for update of c;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_cur.is_cash_customer then
    raise exception using errcode = 'P0001', message = 'IN_USE', detail = jsonb_build_object('reason', 'cash_customer')::text;
  end if;
  if v_cur.is_active then
    update public.customers c set is_active = false, updated_at = now(), updated_by = auth.uid()
     where c.company_id = p_company_id and c.id = p_customer_id;
    perform private.audit_event(p_company_id, 'customer_deactivate', 'customers', p_customer_id, v_cur.code,
      jsonb_build_object('name', v_cur.name));
  end if;
  return jsonb_build_object('id', p_customer_id, 'is_active', false);
end $$;

-- ================================================================ customer_statement
-- Result {customer:{id, code, name, currency}, from, to, currency, opening_balance, rows:[{entry_id, number, entry_date, line_no, source_type,
-- description, memo, branch_id, debit, credit, balance}], totals:{debit, credit}, closing_balance, truncated, branch_scoped}.
-- p_from null = from the beginning; p_to null = today (company date). Amounts in the customer's currency (decision E).
create or replace function public.customer_statement(p_company_id uuid, p_customer_id uuid, p_from date default null, p_to date default null)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $$
declare
  v_member uuid;
  v_all boolean;
  v_c public.customers%rowtype;
  v_from date := coalesce(p_from, date '0001-01-01');
  v_to date;
  v_open numeric;
  v_dr numeric;
  v_cr numeric;
  v_rows jsonb;
  v_n int;
begin
  v_member := private.authorize(p_company_id, 'sales.customers.view', null, false);
  select m.all_branches into v_all from public.company_members m where m.company_id = p_company_id and m.id = v_member;

  select c.* into v_c
    from public.customers c
   where c.company_id = p_company_id and c.id = p_customer_id
     and (v_all or c.all_branches
          or exists (select 1 from public.customer_branches cb
                       join public.member_branches mb on mb.company_id = cb.company_id and mb.branch_id = cb.branch_id
                      where cb.company_id = c.company_id and cb.customer_id = c.id and mb.member_id = v_member));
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
           case when v_c.currency = 'SDG' then l.debit when l.debit > 0 then l.amount_currency else 0 end as dr,
           case when v_c.currency = 'SDG' then l.credit when l.credit > 0 then l.amount_currency else 0 end as cr
      from public.journal_lines l
     where l.company_id = p_company_id and l.party_type = 'customer' and l.party_id = p_customer_id
       and (v_c.currency = 'SDG' or l.currency = 'USD')
       and (v_all or exists (select 1 from public.member_branches mb
                              where mb.company_id = l.company_id and mb.member_id = v_member and mb.branch_id = l.branch_id))
       and l.entry_date <= v_to)
  select coalesce(sum(s.dr - s.cr) filter (where s.entry_date < v_from), 0),
         coalesce(sum(s.dr) filter (where s.entry_date >= v_from), 0),
         coalesce(sum(s.cr) filter (where s.entry_date >= v_from), 0),
         count(*) filter (where s.entry_date >= v_from)
    into v_open, v_dr, v_cr, v_n
    from s;

  with s as (
    select l.entry_id, e.number, l.entry_date, l.line_no, e.source_type, e.description, l.memo, l.branch_id,
           case when v_c.currency = 'SDG' then l.debit when l.debit > 0 then l.amount_currency else 0 end as dr,
           case when v_c.currency = 'SDG' then l.credit when l.credit > 0 then l.amount_currency else 0 end as cr
      from public.journal_lines l
      join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
     where l.company_id = p_company_id and l.party_type = 'customer' and l.party_id = p_customer_id
       and (v_c.currency = 'SDG' or l.currency = 'USD')
       and (v_all or exists (select 1 from public.member_branches mb
                              where mb.company_id = l.company_id and mb.member_id = v_member and mb.branch_id = l.branch_id))
       and l.entry_date >= v_from and l.entry_date <= v_to
     order by l.entry_date, e.number, l.line_no
     limit 2000),
  w as (select x.*, sum(x.dr - x.cr) over (order by x.entry_date, x.number, x.line_no) as run from s x)
  select coalesce(jsonb_agg(jsonb_build_object(
           'entry_id', w.entry_id, 'number', w.number, 'entry_date', w.entry_date, 'line_no', w.line_no,
           'source_type', w.source_type, 'description', w.description, 'memo', w.memo, 'branch_id', w.branch_id,
           'debit', w.dr, 'credit', w.cr, 'balance', v_open + w.run) order by w.entry_date, w.number, w.line_no), '[]'::jsonb)
    into v_rows
    from w;

  return jsonb_build_object(
    'customer', jsonb_build_object('id', v_c.id, 'code', v_c.code, 'name', v_c.name, 'currency', v_c.currency),
    'from', p_from, 'to', v_to, 'currency', v_c.currency,
    'opening_balance', v_open, 'rows', v_rows,
    'totals', jsonb_build_object('debit', v_dr, 'credit', v_cr),
    'closing_balance', v_open + v_dr - v_cr,
    'truncated', v_n > 2000,
    'branch_scoped', not v_all);
end $$;

revoke execute on function public.customer_upsert(uuid, jsonb), public.customer_deactivate(uuid, uuid),
  public.customer_statement(uuid, uuid, date, date) from public, anon;
grant execute on function public.customer_upsert(uuid, jsonb), public.customer_deactivate(uuid, uuid),
  public.customer_statement(uuid, uuid, date, date) to authenticated;

-- ================================================================ onboarding_create_company (latest earlier body: 20261218000012, plus the marked T004 addition)
create or replace function public.onboarding_create_company(p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $mz13_onboarding$
declare
  v_uid uuid := auth.uid();
  v_errors jsonb := '[]'::jsonb;
  v_request uuid;
  v_name text;
  v_branch_name text;
  v_activity text := 'other';
  v_usd numeric;
  v_tax boolean := false;
  v_settings jsonb;
  v_prev_company uuid;
  v_prev_branch uuid;
  v_company uuid := gen_random_uuid();
  v_branch uuid := gen_random_uuid();
  v_member uuid := gen_random_uuid();
begin
  if v_uid is null then
    raise exception using errcode = 'P0001', message = 'NOT_AUTHENTICATED';
  end if;

  -- ---------------------------------------------------------------- validation
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'payload', 'code', 'invalid')))::text;
  end if;

  begin
    if jsonb_typeof(p_payload -> 'request_id') is distinct from 'string' then raise exception 'x'; end if;
    v_request := (p_payload ->> 'request_id')::uuid;
  exception when others then
    v_errors := v_errors || jsonb_build_object('field', 'request_id', 'code', 'invalid');
  end;

  if jsonb_typeof(p_payload -> 'name') = 'string' then
    v_name := regexp_replace(p_payload ->> 'name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_name is null or v_name = '' or char_length(v_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'name', 'code', 'invalid');
  end if;

  if jsonb_typeof(p_payload -> 'branch_name') = 'string' then
    v_branch_name := regexp_replace(p_payload ->> 'branch_name', '^[[:space:]\u00a0]+|[[:space:]\u00a0]+$', '', 'g');
  end if;
  if v_branch_name is null or v_branch_name = '' or char_length(v_branch_name) > 120 then
    v_errors := v_errors || jsonb_build_object('field', 'branch_name', 'code', 'invalid');
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'activity_type'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'activity_type') = 'string'
       and (p_payload ->> 'activity_type') in ('supermarket', 'wholesale', 'other') then
      v_activity := p_payload ->> 'activity_type';
    else
      v_errors := v_errors || jsonb_build_object('field', 'activity_type', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'usd_rate'), 'null') <> 'null' then
    -- numeric(20,8) in T002: > 0, < 1e12, at most 8 decimals
    if jsonb_typeof(p_payload -> 'usd_rate') = 'number'
       and (p_payload ->> 'usd_rate')::numeric > 0
       and (p_payload ->> 'usd_rate')::numeric < 1000000000000
       and (p_payload ->> 'usd_rate')::numeric = round((p_payload ->> 'usd_rate')::numeric, 8) then
      v_usd := (p_payload ->> 'usd_rate')::numeric;
    else
      v_errors := v_errors || jsonb_build_object('field', 'usd_rate', 'code', 'invalid');
    end if;
  end if;

  if coalesce(jsonb_typeof(p_payload -> 'tax_enabled'), 'null') <> 'null' then
    if jsonb_typeof(p_payload -> 'tax_enabled') = 'boolean' then
      v_tax := (p_payload ->> 'tax_enabled')::boolean;
    else
      v_errors := v_errors || jsonb_build_object('field', 'tax_enabled', 'code', 'invalid');
    end if;
  end if;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- idempotency
  -- A replay with the same request_id returns the ORIGINAL result and ignores any payload change
  -- (double-click guard).
  -- Serialize concurrent calls with the same (user, request); the second one waits, then sees the row.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text || v_request::text, 0));
  select r.company_id, r.branch_id into v_prev_company, v_prev_branch
    from private.onboarding_requests r
   where r.user_id = v_uid and r.request_id = v_request;
  if v_prev_company is not null then
    return jsonb_build_object('company_id', v_prev_company, 'branch_id', v_prev_branch);
  end if;

  -- ---------------------------------------------------------------- create
  -- Pre-set the member id so the audit rows of every insert below carry it.
  perform set_config('mizan.member_id', v_member::text, true);

  v_settings := jsonb_build_object('tax_enabled', v_tax);
  if v_usd is not null then
    v_settings := v_settings || jsonb_build_object('onboarding_usd_rate', v_usd);  -- T002 turns it into exchange_rates
  end if;

  -- plan limits: trial = 3 branches, 5 terminals, 10 users
  insert into public.companies (id, name, activity_type, status, trial_ends_at, max_branches, max_terminals, max_users, settings, created_by)
  values (v_company, v_name, v_activity, 'trial', now() + interval '14 days', 3, 5, 10, v_settings, v_uid);

  insert into public.branches (id, company_id, code, name_ar, created_by)
  values (v_branch, v_company, 'MAIN', v_branch_name, v_uid);

  insert into public.warehouses (company_id, branch_id, code, name_ar, kind, is_default_sales, created_by)
  values (v_company, v_branch, 'MAIN', v_branch_name, 'normal', true, v_uid),
         (v_company, null, 'TRANSIT', 'مخزن الانتقال', 'transit', false, v_uid);

  insert into public.company_members (id, company_id, user_id, role, all_branches, status, created_by)
  values (v_member, v_company, v_uid, 'owner', true, 'active', v_uid);

  insert into public.profiles (user_id, last_company_id)
  values (v_uid, v_company)
  on conflict (user_id) do update
    set last_company_id = excluded.last_company_id, updated_at = now();

  insert into private.onboarding_requests (user_id, request_id, company_id, branch_id)
  values (v_uid, v_request, v_company, v_branch);

  -- ---------------------------------------------------------------- T002 Task 1: chart of accounts
  -- Template by activity ('other' uses the supermarket one), then one company-level mapping per system key.
  -- Later T002 tasks append their onboarding steps below this block (fiscal year, cash box, ...).
  with t as (
    select c.code, c.parent_code, c.name_ar, c.name_en, c.type, c.is_group, c.normal_balance, c.system_key, c.is_control, c.is_cost_sensitive,
           gen_random_uuid() as id
      from private.coa_templates c
     where c.activity_type = case when v_activity = 'wholesale' then 'wholesale' else 'supermarket' end)
  insert into public.accounts (id, company_id, parent_id, code, name_ar, name_en, type, is_group, normal_balance, system_key, is_control, is_cost_sensitive, created_by)
  select t.id, v_company, p.id, t.code, t.name_ar, t.name_en, t.type, t.is_group, t.normal_balance, t.system_key, t.is_control, t.is_cost_sensitive, v_uid
    from t left join t p on p.code = t.parent_code;

  insert into public.account_mappings (company_id, branch_id, key, account_id, created_by)
  select a.company_id, null, a.system_key, a.id, v_uid
    from public.accounts a
   where a.company_id = v_company and a.system_key is not null;
  -- ---------------------------------------------------------------- end T002 Task 1

  -- ---------------------------------------------------------------- T002 Task 2: fiscal year
  -- The current calendar year in the company's timezone (default Africa/Khartoum), January-December,
  -- with twelve open monthly periods.
  with c as (
    select extract(year from (now() at time zone co.timezone))::int as yr
      from public.companies co where co.id = v_company),
  y as (
    insert into public.fiscal_years (company_id, start_date, end_date, created_by)
    select v_company, make_date(c.yr, 1, 1), make_date(c.yr, 12, 31), v_uid from c
    returning id, start_date)
  insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date, created_by)
  select v_company, y.id,
         (y.start_date + make_interval(months => m.n))::date,
         ((y.start_date + make_interval(months => m.n + 1))::date - 1),
         v_uid
    from y cross join generate_series(0, 11) as m(n);
  -- ---------------------------------------------------------------- end T002 Task 2

  -- ---------------------------------------------------------------- T002 Task 5: main cash box and USD rate
  -- The main branch's SDG box is account 1111 (cash key); a usd_rate in the payload becomes the first exchange rate.
  insert into public.cash_accounts (company_id, branch_id, account_id, kind, name, currency, created_by)
  select v_company, v_branch, a.id, 'cash', a.name_ar, 'SDG', v_uid
    from public.accounts a where a.company_id = v_company and a.system_key = 'cash';
  if v_usd is not null then
    insert into public.exchange_rates (company_id, currency, rate, effective_at, entered_by)
    values (v_company, 'USD', v_usd, clock_timestamp(), v_uid);
  end if;
  -- ---------------------------------------------------------------- end T002 Task 5

  -- ---------------------------------------------------------------- T003 Task 1: price lists and units
  -- «قطاعي» (the default list) and «جملة»; the units a Sudanese shop starts with.
  insert into public.price_lists (company_id, name_ar, name_en, is_default, created_by)
  values (v_company, 'قطاعي', 'Retail', true, v_uid),
         (v_company, 'جملة', 'Wholesale', false, v_uid);
  insert into public.units (company_id, name_ar, name_en, allows_fractions, created_by)   -- T003 9c (O22): weight and volume take fractions
  values (v_company, 'حبة', 'Piece', false, v_uid),
         (v_company, 'كرتونة', 'Carton', false, v_uid),
         (v_company, 'كيلو', 'Kilogram', true, v_uid),
         (v_company, 'جرام', 'Gram', true, v_uid),
         (v_company, 'لتر', 'Liter', true, v_uid);
  -- ---------------------------------------------------------------- end T003 Task 1

  -- ---------------------------------------------------------------- T004 Task 1: the cash customer
  -- «عميل نقدي»: open to every branch, SDG, no credit limit, never deactivated; on the default price list.
  insert into public.customers (company_id, code, name, currency, all_branches, is_cash_customer, price_list_id, created_by)
  select v_company, 'CASH', 'عميل نقدي', 'SDG', true, true, l.id, v_uid
    from public.price_lists l where l.company_id = v_company and l.is_default;
  -- ---------------------------------------------------------------- end T004 Task 1

  return jsonb_build_object('company_id', v_company, 'branch_id', v_branch);
end $mz13_onboarding$;

revoke execute on function public.onboarding_create_company(jsonb) from public, anon;
grant execute on function public.onboarding_create_company(jsonb) to authenticated;

-- ================================================================ backfill of existing companies
-- Every company without a cash customer gets one (what onboarding now gives a new company). Idempotent: a company that has one is
-- skipped, so a second run changes nothing (CI job db-upgrade runs exactly this block again between the BEGIN / END markers). Runs without a
-- request: auth.uid() is null here, which private.audit_trigger records as null. The code is 'CASH'; the price list is the company's
-- default (null when the company has none).
-- ==== BEGIN BACKFILL T004-1 ====
do $$
declare
  r record;
begin
  for r in select c.id from public.companies c order by c.created_at, c.id loop
    if not exists (select 1 from public.customers x where x.company_id = r.id and x.is_cash_customer) then
      insert into public.customers (company_id, code, name, currency, all_branches, is_cash_customer, price_list_id)
      values (r.id, 'CASH', 'عميل نقدي', 'SDG', true, true,
              (select l.id from public.price_lists l where l.company_id = r.id and l.is_default));
    end if;
  end loop;
end $$;
-- ==== END BACKFILL T004-1 ====
