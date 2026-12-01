-- T002 Task 4: the double-entry journal engine (PRD 02 §3, TRD 01 §9-10, TRD 03 §4/§11, database.md §2).
-- Adds public.journal_entries, public.journal_lines, the deferred balance check private.check_entry_balanced,
-- the immutability guard private.journal_guard, the engine private.post_journal / private.reverse_journal, the manual
-- RPCs journal_save_draft / journal_post / journal_reverse and fiscal_year_close (moved here from Task 2).
-- Decisions (controller amendments A-I of Task 4):
--  * debit/credit are SDG = round_money(amount in the line currency x rate); the line keeps currency, amount_currency
--    and exchange_rate. A document reads one instant (clock_timestamp) and one rate per currency at it (F).
--  * Rounding: an entry with a foreign-currency line may differ by at most 1 SDG after per-line rounding; that
--    difference goes to the 'rounding' key (5515) on the entry's branch. An SDG-only entry has nothing to round and must
--    balance exactly (100 / 99 => UNBALANCED_ENTRY). Anything larger => UNBALANCED_ENTRY.
--  * Every line carries company_id and branch_id (B): the line's own branch or the entry's.
--  * Drafts keep their lines as jsonb (journal_entries.draft_lines), so journal_lines only ever holds posted lines,
--    which never change (guard trigger) and always balance (deferred constraint trigger). A manual entry's source is
--    itself (source_type 'manual', source_id = id) and post_journal posts that draft row in place.
--  * A reversal is entry (source_type 'reversal', source_id = reversal_of = the original); the original becomes
--    'reversed'. journal_reverse reverses manual entries only (automatic entries are cancelled through their source
--    document, PRD 02 §3); year_close and opening entries are never reversed (I).
--  * year_close is the only source that may post to current_year_earnings (C) and that skips assert_period_open (D).
--  * Task 7b (owner decision 2026-11-30): every branch nets to zero inside every entry. After the lines (rounding included)
--    are built, a branch whose SDG debits - credits is not zero is settled against the others on the 'interbranch' key
--    (1155): positive branches against negative ones, each list ordered by branch id, greedy; one pair of SDG lines per
--    settlement (Cr on the positive branch toward the negative one, Dr on the negative branch toward the positive one),
--    each carrying the other branch in journal_lines.counterparty_branch_id. The added lines count toward the 1000-line
--    cap. 1155 takes no other line: a module or manual line on it => system_only; only a reversal copies 1155 lines (with
--    their counterparty), and a reversal of a per-branch balanced entry is per-branch balanced, so it adds none.
--    year_close and opening entries balance per branch by construction; if one did not, UNBALANCED_ENTRY.

-- ================================================================ journal_entries
create table public.journal_entries (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete restrict,
  branch_id   uuid not null,
  entry_date  date not null,
  number      text,
  status      text not null default 'draft' check (status in ('draft', 'posted', 'reversed')),
  source_type text not null check (source_type ~ '^[a-z][a-z_]{0,39}$'),
  source_id   uuid not null,
  reversal_of uuid,
  description text check (char_length(description) <= 500),
  draft_lines jsonb,
  posted_at   timestamptz,
  posted_by   uuid,
  created_at  timestamptz not null default now(),
  created_by  uuid,
  updated_at  timestamptz not null default now(),
  updated_by  uuid,
  unique (company_id, id),  -- target of the composite FKs from journal_lines and reversal_of
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, reversal_of) references public.journal_entries (company_id, id) on delete restrict,
  check ((status = 'draft') = (number is null)),
  check ((status = 'draft') = (posted_at is null)),
  check (status = 'draft' or draft_lines is null),
  check (status <> 'draft' or source_type = 'manual'),
  check (reversal_of is null or (source_type = 'reversal' and reversal_of = source_id)),
  check (reversal_of is distinct from id)
);
-- one posted entry per source document (idempotency, database.md §9.5)
create unique index journal_entries_source_uq on public.journal_entries (company_id, source_type, source_id)
  where status = 'posted';
create unique index journal_entries_number_uq on public.journal_entries (company_id, number) where number is not null;
create index journal_entries_branch_date_idx on public.journal_entries (company_id, branch_id, entry_date);
create index journal_entries_date_idx on public.journal_entries (company_id, entry_date);
create index journal_entries_reversal_idx on public.journal_entries (company_id, reversal_of);

-- ================================================================ journal_lines
create table public.journal_lines (
  id              uuid primary key default gen_random_uuid(),
  company_id      uuid not null references public.companies (id) on delete restrict,
  entry_id        uuid not null,
  line_no         int not null check (line_no > 0),
  account_id      uuid not null,
  branch_id       uuid not null,
  entry_date      date not null,  -- copy of the entry date, for ledger and report scans
  debit           numeric(20, 4) not null default 0 check (debit >= 0),
  credit          numeric(20, 4) not null default 0 check (credit >= 0),
  currency        text not null check (currency in ('SDG', 'USD')),
  amount_currency numeric(20, 4) not null check (amount_currency > 0),
  exchange_rate   numeric(20, 8) not null check (exchange_rate > 0),
  party_type      text check (party_type in ('customer', 'supplier', 'employee')),
  party_id        uuid,
  memo            text check (char_length(memo) <= 500),
  -- Task 7b: the other branch of an inter-branch balancing line; set exactly on the company's interbranch account (1155)
  counterparty_branch_id uuid,
  created_at      timestamptz not null default now(),
  check ((debit > 0 and credit = 0) or (credit > 0 and debit = 0)),
  check (currency <> 'SDG' or exchange_rate = 1),
  check ((party_type is null) = (party_id is null)),
  check (counterparty_branch_id is distinct from branch_id),
  unique (company_id, entry_id, line_no),
  foreign key (company_id, entry_id) references public.journal_entries (company_id, id) on delete restrict,
  foreign key (company_id, account_id) references public.accounts (company_id, id) on delete restrict,
  foreign key (company_id, branch_id) references public.branches (company_id, id) on delete restrict,
  foreign key (company_id, counterparty_branch_id) references public.branches (company_id, id) on delete restrict
);
create index journal_lines_account_date_idx on public.journal_lines (company_id, account_id, entry_date);
create index journal_lines_branch_date_idx on public.journal_lines (company_id, branch_id, entry_date);
create index journal_lines_party_idx on public.journal_lines (company_id, party_type, party_id) where party_id is not null;
-- full (not partial) index: it backs the (company_id, counterparty_branch_id) foreign key (invariant 3)
create index journal_lines_counterparty_idx on public.journal_lines (company_id, counterparty_branch_id);

-- ================================================================ RLS, grants, audit
alter table public.journal_entries enable row level security;
alter table public.journal_lines enable row level security;
alter table public.journal_entries force row level security;
alter table public.journal_lines force row level security;

revoke all on public.journal_entries, public.journal_lines from public, anon, authenticated;
grant select on public.journal_entries, public.journal_lines to authenticated;

-- Final review I1: the books are a sensitive table (TRD 01 §5): branch scope AND a permission that already shows them
-- (reports.profit.view or accounting.journal.post). A cashier or storekeeper of the branch reads nothing here.
create policy journal_entries_select on public.journal_entries
  for select to authenticated using (
    ((select private.has_permission(company_id, 'reports.profit.view'))
     or (select private.has_permission(company_id, 'accounting.journal.post')))
    and (select private.can_access_branch(company_id, branch_id)));
create policy journal_lines_select on public.journal_lines
  for select to authenticated using (
    ((select private.has_permission(company_id, 'reports.profit.view'))
     or (select private.has_permission(company_id, 'accounting.journal.post')))
    and (select private.can_access_branch(company_id, branch_id)));

create trigger audit_journal_entries after insert or update or delete on public.journal_entries
  for each row execute function private.audit_trigger();
create trigger audit_journal_lines after insert or update or delete on public.journal_lines
  for each row execute function private.audit_trigger();

-- ================================================================ private.check_entry_balanced
-- Deferred constraint trigger on both tables: at commit (or SET CONSTRAINTS ... IMMEDIATE) every touched entry is
-- re-summed as a whole, so lines inserted in one statement or several are judged together. A posted/reversed entry
-- needs at least two lines and SDG debits = SDG credits exactly (post_journal adds the rounding line before);
-- a draft has no lines at all.
-- SECURITY DEFINER: the check runs at commit, after the posting RPC has returned, i.e. as the session role under forced
-- RLS; as a definer it always sees the whole entry (header and every line), whatever branches the committer can see.
create or replace function private.check_entry_balanced()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_entry uuid;
  v_status text;
  v_n int;
  v_dr numeric;
  v_cr numeric;
begin
  if tg_table_name = 'journal_lines' then
    v_entry := new.entry_id;
  else
    v_entry := new.id;
  end if;
  select e.status into v_status from public.journal_entries e where e.company_id = new.company_id and e.id = v_entry;
  select count(*)::int, coalesce(sum(l.debit), 0), coalesce(sum(l.credit), 0) into v_n, v_dr, v_cr
    from public.journal_lines l where l.company_id = new.company_id and l.entry_id = v_entry;
  if (v_status = 'draft' and v_n > 0) or (v_status <> 'draft' and (v_n < 2 or v_dr <> v_cr)) then
    raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY',
      detail = jsonb_build_object('entry_id', v_entry, 'debit', v_dr, 'credit', v_cr, 'difference', v_dr - v_cr)::text;
  end if;
  return null;
end $$;

create constraint trigger journal_lines_balanced after insert on public.journal_lines
  deferrable initially deferred for each row execute function private.check_entry_balanced();
create constraint trigger journal_entries_balanced after insert or update on public.journal_entries
  deferrable initially deferred for each row when (new.status <> 'draft')
  execute function private.check_entry_balanced();

-- ================================================================ private.journal_guard
-- Posted books never change, whoever writes (API roles have no write grant at all; this also binds definer code):
-- journal_lines are never updated or deleted; an entry leaves 'draft' only forwards, and a posted entry may only
-- become 'reversed'. Correction = reversal entry.
create or replace function private.journal_guard()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_table_name = 'journal_entries' then
    if old.status = 'draft' then
      if tg_op = 'DELETE' then
        return old;
      end if;
      return new;
    end if;
    if tg_op = 'UPDATE' and old.status = 'posted' and new.status = 'reversed'
       and (to_jsonb(new) - array['status', 'updated_at', 'updated_by'])
           = (to_jsonb(old) - array['status', 'updated_at', 'updated_by']) then
      return new;
    end if;
  end if;
  raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT',
    detail = jsonb_build_object('table', tg_table_name, 'reason', 'posted_is_immutable')::text;
end $$;

create trigger journal_entries_guard before update or delete on public.journal_entries
  for each row execute function private.journal_guard();
create trigger journal_lines_guard before update or delete on public.journal_lines
  for each row execute function private.journal_guard();

-- ================================================================ private.journal_line_counterparty (Task 7b)
-- A line carries counterparty_branch_id exactly when its account is the company's interbranch account (1155), whoever
-- writes it. SECURITY DEFINER: reads the account whatever the inserting role may see.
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
  return new;
end $$;

create trigger journal_lines_counterparty before insert on public.journal_lines
  for each row execute function private.journal_line_counterparty();

revoke execute on function private.check_entry_balanced(), private.journal_guard(), private.journal_line_counterparty()
  from public, anon, authenticated;

-- ================================================================ private.post_journal
-- Creates one posted, balanced entry from any module, inside the caller's transaction (TRD 03 §11).
-- p_lines: [{account_id | account_key, debit | credit (in the line currency), currency?, exchange_rate?, branch_id?,
--            party_type?, party_id?, memo?, counterparty_branch_id? (reversal of a 1155 line only)}, ...] (2..1000 lines;
--            with the rounding and inter-branch lines the entry may not exceed 1000 lines: lines/too_many_lines).
--   currency: SDG | USD, default the account's; a USD account takes USD lines only (G).
--   exchange_rate: explicit per line, else 1 for SDG, else current_rate at the document instant (one per currency).
--   amounts: JSON numbers > 0 on exactly one side; SDG at most 2 decimals, USD at most 4.
--   branch_id: default p_branch; must be a branch of the company, active (except for reversal / year_close lines); a line
--              on a cash box / bank account (cash_accounts) must carry that box's branch (branch_id/cash_box_branch).
--   account_key: a system key resolved through private.mapped_account for the line's branch.
-- source_type 'manual': p_source_id is the draft entry, posted in place. Any other source: a new entry; a source that
-- already has a posted entry => DUPLICATE. 'year_close' skips assert_period_open (its periods are closed by then).
-- Errors: VALIDATION_FAILED {errors:[{field, code, line?}]}, UNBALANCED_ENTRY, PERIOD_CLOSED, DUPLICATE,
-- DOCUMENT_NOT_DRAFT / NOT_FOUND (manual draft). Returns the entry id.
create or replace function private.post_journal(
  p_company uuid, p_branch uuid, p_date date, p_source_type text, p_source_id uuid, p_description text, p_lines jsonb)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_at timestamptz := clock_timestamp();   -- the document instant: every looked-up rate is read at it
  v_close boolean := p_source_type = 'year_close';
  v_reversal boolean := p_source_type = 'reversal';
  v_errors jsonb := '[]'::jsonb;
  v_rates jsonb := '{}'::jsonb;            -- currency -> the one rate this document uses for it (explicit or looked up)
  v_looked jsonb := '{}'::jsonb;           -- currency -> current_rate at v_at (looked up once)
  v_rows jsonb := '[]'::jsonb;             -- normalized lines
  v_line jsonb;
  v_i int := 0;
  v_active boolean;
  v_acc public.accounts%rowtype;
  v_acc_id uuid;
  v_branch uuid;
  v_cur text;
  v_rate numeric;
  v_amt numeric;
  v_side text;
  v_val numeric;
  v_base numeric;
  v_ptype text;
  v_pid uuid;
  v_memo text;
  v_dr numeric := 0;
  v_cr numeric := 0;
  v_diff numeric;
  v_fx boolean := false;
  v_desc text := nullif(btrim(p_description), '');
  v_status text;
  v_entry uuid;
  v_number text;
  v_cp uuid;                               -- counterparty branch (a reversed 1155 line)
  v_ib uuid;                               -- the interbranch account
  v_pb uuid[];                             -- branches with a positive net (debits > credits), by id
  v_pa numeric[];                          -- ... their nets
  v_nb uuid[];                             -- branches with a negative net, by id
  v_na numeric[];                          -- ... their nets, as positive amounts
  v_pi int;
  v_ni int;
  v_x numeric;
begin
  -- ---------------------------------------------------------------- the entry
  if p_date is null then
    v_errors := v_errors || jsonb_build_object('field', 'entry_date', 'code', 'invalid');
  end if;
  if p_source_type is null or p_source_type !~ '^[a-z][a-z_]{0,39}$' or p_source_id is null then
    v_errors := v_errors || jsonb_build_object('field', 'source', 'code', 'invalid');
  end if;
  if char_length(v_desc) > 500 then
    v_errors := v_errors || jsonb_build_object('field', 'description', 'code', 'invalid');
  end if;
  select b.is_active into v_active from public.branches b where b.company_id = p_company and b.id = p_branch;
  if v_active is null then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found');
  elsif not v_active and not (v_close or v_reversal) then
    v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive');
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array'
     or jsonb_array_length(p_lines) < 2 or jsonb_array_length(p_lines) > 1000 then
    v_errors := v_errors || jsonb_build_object('field', 'lines', 'code', 'invalid');
  end if;
  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- the lines
  for v_line in select e from jsonb_array_elements(p_lines) e loop
    v_i := v_i + 1;
    v_branch := p_branch; v_acc_id := null; v_amt := null; v_side := null; v_rate := null;
    v_ptype := null; v_pid := null; v_memo := null; v_cp := null;

    if jsonb_typeof(v_line) <> 'object' then
      v_errors := v_errors || jsonb_build_object('field', 'line', 'code', 'invalid', 'line', v_i);
      continue;
    end if;

    -- branch dimension
    if coalesce(jsonb_typeof(v_line -> 'branch_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'branch_id') <> 'string' then raise exception 'x'; end if;
        v_branch := (v_line ->> 'branch_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'invalid', 'line', v_i);
        continue;
      end;
      v_active := null;
      select b.is_active into v_active from public.branches b where b.company_id = p_company and b.id = v_branch;
      if v_active is null then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'not_found', 'line', v_i);
        continue;
      elsif not v_active and not (v_close or v_reversal) then
        v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'inactive', 'line', v_i);
        continue;
      end if;
    end if;

    -- account (G): of this company, a leaf, active; 3213 only for the year-close entry (C)
    if coalesce(jsonb_typeof(v_line -> 'account_key'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'account_key') <> 'string'
         or coalesce(jsonb_typeof(v_line -> 'account_id'), 'null') <> 'null' then
        v_errors := v_errors || jsonb_build_object('field', 'account_key', 'code', 'invalid', 'line', v_i);
        continue;
      end if;
      v_acc_id := private.mapped_account(p_company, v_branch, v_line ->> 'account_key');
    elsif coalesce(jsonb_typeof(v_line -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'account_id') <> 'string' then raise exception 'x'; end if;
        v_acc_id := (v_line ->> 'account_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid', 'line', v_i);
        continue;
      end;
    else
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'required', 'line', v_i);
      continue;
    end if;
    select * into v_acc from public.accounts a where a.company_id = p_company and a.id = v_acc_id;
    if not found then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'not_found', 'line', v_i);
      continue;
    elsif v_acc.is_group then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'group', 'line', v_i);
      continue;
    elsif not v_acc.is_active then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'inactive', 'line', v_i);
      continue;
    elsif v_acc.system_key = 'current_year_earnings' and not v_close then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
      continue;
    elsif v_acc.system_key = 'interbranch' and not v_reversal then
      v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
      continue;
    end if;

    -- amount: exactly one side, a JSON number > 0 (0 or null = side absent)
    foreach v_side in array array['debit', 'credit'] loop
      if coalesce(jsonb_typeof(v_line -> v_side), 'null') = 'null' then
        continue;
      end if;
      if jsonb_typeof(v_line -> v_side) <> 'number' or (v_line ->> v_side)::numeric < 0 then
        v_errors := v_errors || jsonb_build_object('field', v_side, 'code', 'invalid', 'line', v_i);
        v_amt := -1;
        exit;
      end if;
      v_val := (v_line ->> v_side)::numeric;
      if v_val > 0 then
        if v_amt is not null then
          v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'both_sides', 'line', v_i);
          v_amt := -1;
          exit;
        end if;
        v_amt := v_val;
      end if;
    end loop;
    if v_amt = -1 then
      continue;
    elsif v_amt is null then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'required', 'line', v_i);
      continue;
    end if;
    v_side := case when coalesce(jsonb_typeof(v_line -> 'debit'), 'null') = 'number'
                        and (v_line ->> 'debit')::numeric > 0 then 'debit' else 'credit' end;

    -- currency
    if coalesce(jsonb_typeof(v_line -> 'currency'), 'null') = 'null' then
      v_cur := v_acc.currency;
    elsif jsonb_typeof(v_line -> 'currency') = 'string' and (v_line ->> 'currency') in ('SDG', 'USD') then
      v_cur := v_line ->> 'currency';
    else
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'invalid', 'line', v_i);
      continue;
    end if;
    if v_acc.currency = 'USD' and v_cur <> 'USD' and not v_close then
      v_errors := v_errors || jsonb_build_object('field', 'currency', 'code', 'account_currency', 'line', v_i);
      continue;
    end if;
    if v_amt <> round(v_amt, case when v_cur = 'SDG' then 2 else 4 end) or v_amt >= 1000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'invalid', 'line', v_i);
      continue;
    end if;

    -- rate (F): explicit on the line, 1 for SDG, else the current rate at the document instant. Either way a document
    -- uses ONE rate per currency: a line whose rate differs from an earlier line's => exchange_rate/conflict.
    if coalesce(jsonb_typeof(v_line -> 'exchange_rate'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'exchange_rate') <> 'number' then
        v_errors := v_errors || jsonb_build_object('field', 'exchange_rate', 'code', 'invalid', 'line', v_i);
        continue;
      end if;
      v_rate := (v_line ->> 'exchange_rate')::numeric;
      if v_rate <= 0 or v_rate >= 1000000000000 or v_rate <> round(v_rate, 8) or (v_cur = 'SDG' and v_rate <> 1) then
        v_errors := v_errors || jsonb_build_object('field', 'exchange_rate', 'code', 'invalid', 'line', v_i);
        continue;
      end if;
    elsif v_cur = 'SDG' then
      v_rate := 1;
    else
      v_rate := (v_looked ->> v_cur)::numeric;
      if v_rate is null then
        v_rate := private.current_rate(p_company, v_cur, v_at);
        v_looked := v_looked || jsonb_build_object(v_cur, v_rate);
      end if;
    end if;
    if v_cur <> 'SDG' then
      if v_rates ? v_cur and (v_rates ->> v_cur)::numeric <> v_rate then
        v_errors := v_errors || jsonb_build_object('field', 'exchange_rate', 'code', 'conflict', 'line', v_i);
        continue;
      end if;
      v_rates := v_rates || jsonb_build_object(v_cur, v_rate);
    end if;

    v_base := private.round_money(v_amt * v_rate);
    if v_base <= 0 or v_base >= 1000000000000000 then
      v_errors := v_errors || jsonb_build_object('field', 'amount', 'code', 'out_of_range', 'line', v_i);
      continue;
    end if;

    -- party (both or neither) and memo
    if coalesce(jsonb_typeof(v_line -> 'party_type'), 'null') <> 'null'
       or coalesce(jsonb_typeof(v_line -> 'party_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'party_type') is distinct from 'string'
           or (v_line ->> 'party_type') not in ('customer', 'supplier', 'employee')
           or jsonb_typeof(v_line -> 'party_id') is distinct from 'string' then
          raise exception 'x';
        end if;
        v_ptype := v_line ->> 'party_type';
        v_pid := (v_line ->> 'party_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'party', 'code', 'invalid', 'line', v_i);
        continue;
      end;
    end if;
    if coalesce(jsonb_typeof(v_line -> 'memo'), 'null') <> 'null' then
      if jsonb_typeof(v_line -> 'memo') <> 'string' or char_length(v_line ->> 'memo') > 500 then
        v_errors := v_errors || jsonb_build_object('field', 'memo', 'code', 'invalid', 'line', v_i);
        continue;
      end if;
      v_memo := nullif(btrim(v_line ->> 'memo'), '');
    end if;

    -- counterparty (Task 7b): the engine sets it below; a reversal copies it from a 1155 line, and only there
    if coalesce(jsonb_typeof(v_line -> 'counterparty_branch_id'), 'null') <> 'null' then
      if not v_reversal or v_acc.system_key is distinct from 'interbranch' then
        v_errors := v_errors || jsonb_build_object('field', 'counterparty_branch_id', 'code', 'not_allowed', 'line', v_i);
        continue;
      end if;
      begin
        if jsonb_typeof(v_line -> 'counterparty_branch_id') <> 'string' then raise exception 'x'; end if;
        v_cp := (v_line ->> 'counterparty_branch_id')::uuid;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'counterparty_branch_id', 'code', 'invalid', 'line', v_i);
        continue;
      end;
      if v_cp = v_branch
         or not exists (select 1 from public.branches b where b.company_id = p_company and b.id = v_cp) then
        v_errors := v_errors || jsonb_build_object('field', 'counterparty_branch_id', 'code', 'invalid', 'line', v_i);
        continue;
      end if;
    elsif v_acc.system_key = 'interbranch' then
      v_errors := v_errors || jsonb_build_object('field', 'counterparty_branch_id', 'code', 'required', 'line', v_i);
      continue;
    end if;

    -- a cash box / bank account moves only on its own branch (final review I4): otherwise a box's balance would depend on
    -- the branches the viewer can see (report_cash_movement). Vouchers, transfers and opening rows comply by construction.
    if exists (select 1 from public.cash_accounts c
                where c.company_id = p_company and c.account_id = v_acc_id and c.branch_id <> v_branch) then
      v_errors := v_errors || jsonb_build_object('field', 'branch_id', 'code', 'cash_box_branch', 'line', v_i);
      continue;
    end if;

    if v_cur <> 'SDG' then
      v_fx := true;
    end if;
    if v_side = 'debit' then v_dr := v_dr + v_base; else v_cr := v_cr + v_base; end if;
    v_rows := v_rows || jsonb_build_object(
      'account_id', v_acc_id, 'branch_id', v_branch, 'currency', v_cur, 'amount', v_amt, 'rate', v_rate,
      'debit', case when v_side = 'debit' then v_base else 0 end,
      'credit', case when v_side = 'credit' then v_base else 0 end,
      'party_type', v_ptype, 'party_id', v_pid, 'memo', v_memo, 'counterparty_branch_id', v_cp);
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
  end if;

  -- ---------------------------------------------------------------- balance and rounding (Review Focus 1)
  v_diff := v_dr - v_cr;
  if v_diff <> 0 then
    if not v_fx or abs(v_diff) > 1 then
      raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY',
        detail = jsonb_build_object('debit', v_dr, 'credit', v_cr, 'difference', v_diff)::text;
    end if;
    v_rows := v_rows || jsonb_build_object(
      'account_id', private.mapped_account(p_company, p_branch, 'rounding'), 'branch_id', p_branch,
      'currency', 'SDG', 'amount', abs(v_diff), 'rate', 1,
      'debit', case when v_diff < 0 then -v_diff else 0 end,
      'credit', case when v_diff > 0 then v_diff else 0 end,
      'party_type', null, 'party_id', null, 'memo', null, 'counterparty_branch_id', null);
  end if;

  -- ---------------------------------------------------------------- every branch nets to zero (Task 7b)
  -- The entry balances in total here, so the positive nets add up to the negative ones exactly.
  select coalesce(array_agg(x.b order by x.b) filter (where x.n > 0), '{}'::uuid[]),
         coalesce(array_agg(x.n order by x.b) filter (where x.n > 0), '{}'::numeric[]),
         coalesce(array_agg(x.b order by x.b) filter (where x.n < 0), '{}'::uuid[]),
         coalesce(array_agg(- x.n order by x.b) filter (where x.n < 0), '{}'::numeric[])
    into v_pb, v_pa, v_nb, v_na
    from (select (r ->> 'branch_id')::uuid as b, sum((r ->> 'debit')::numeric - (r ->> 'credit')::numeric) as n
            from jsonb_array_elements(v_rows) r
           group by 1) x;
  if cardinality(v_pb) > 0 then
    if v_close or p_source_type = 'opening' then
      -- these entries balance per branch by construction (fiscal_year_close, opening_rows): never paired
      raise exception using errcode = 'P0001', message = 'UNBALANCED_ENTRY',
        detail = jsonb_build_object('reason', 'branch_not_balanced', 'branch_id', v_pb[1], 'difference', v_pa[1])::text;
    end if;
    v_ib := private.mapped_account(p_company, p_branch, 'interbranch');
    v_pi := 1;
    v_ni := 1;
    while v_pi <= cardinality(v_pb) and v_ni <= cardinality(v_nb) loop
      v_x := least(v_pa[v_pi], v_na[v_ni]);
      v_rows := v_rows || jsonb_build_array(
        jsonb_build_object('account_id', v_ib, 'branch_id', v_pb[v_pi], 'currency', 'SDG', 'amount', v_x, 'rate', 1,
                           'debit', 0, 'credit', v_x, 'party_type', null, 'party_id', null, 'memo', null,
                           'counterparty_branch_id', v_nb[v_ni]),
        jsonb_build_object('account_id', v_ib, 'branch_id', v_nb[v_ni], 'currency', 'SDG', 'amount', v_x, 'rate', 1,
                           'debit', v_x, 'credit', 0, 'party_type', null, 'party_id', null, 'memo', null,
                           'counterparty_branch_id', v_pb[v_pi]));
      v_pa[v_pi] := v_pa[v_pi] - v_x;
      v_na[v_ni] := v_na[v_ni] - v_x;
      if v_pa[v_pi] = 0 then
        v_pi := v_pi + 1;
      end if;
      if v_na[v_ni] = 0 then
        v_ni := v_ni + 1;
      end if;
    end loop;
  end if;
  if jsonb_array_length(v_rows) > 1000 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'lines', 'code', 'too_many_lines', 'max', 1000)))::text;
  end if;

  -- ---------------------------------------------------------------- period, source, number
  if not v_close then
    perform private.assert_period_open(p_company, p_date);
  end if;

  if p_source_type = 'manual' then
    select e.status into v_status from public.journal_entries e
     where e.company_id = p_company and e.id = p_source_id for update;
    if v_status is null then
      raise exception using errcode = 'P0001', message = 'NOT_FOUND';
    elsif v_status <> 'draft' then
      raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_status)::text;
    end if;
    v_entry := p_source_id;
  elsif exists (select 1 from public.journal_entries e
                 where e.company_id = p_company and e.source_type = p_source_type and e.source_id = p_source_id
                   and e.status = 'posted') then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'source_id')::text;
  end if;

  -- last lock taken (TRD 01 §8): the sequence row
  v_number := private.next_number(p_company, p_branch, 'journal');

  begin
    if v_entry is not null then
      update public.journal_entries e
         set branch_id = p_branch, entry_date = p_date, description = v_desc, status = 'posted', number = v_number,
             draft_lines = null, posted_at = v_at, posted_by = auth.uid(), updated_at = now(), updated_by = auth.uid()
       where e.company_id = p_company and e.id = v_entry;
    else
      v_entry := gen_random_uuid();
      insert into public.journal_entries (id, company_id, branch_id, entry_date, number, status, source_type, source_id,
                                          reversal_of, description, posted_at, posted_by, created_by)
      values (v_entry, p_company, p_branch, p_date, v_number, 'posted', p_source_type, p_source_id,
              case when v_reversal then p_source_id end, v_desc, v_at, auth.uid(), auth.uid());
    end if;
  exception when unique_violation then
    -- a concurrent post of the same source committed first
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'source_id')::text;
  end;

  insert into public.journal_lines (company_id, entry_id, line_no, account_id, branch_id, entry_date, debit, credit,
                                    currency, amount_currency, exchange_rate, party_type, party_id, memo,
                                    counterparty_branch_id)
  select p_company, v_entry, r.n::int, (r.l ->> 'account_id')::uuid, (r.l ->> 'branch_id')::uuid, p_date,
         (r.l ->> 'debit')::numeric, (r.l ->> 'credit')::numeric, r.l ->> 'currency',
         (r.l ->> 'amount')::numeric, (r.l ->> 'rate')::numeric,
         r.l ->> 'party_type', (r.l ->> 'party_id')::uuid, r.l ->> 'memo', (r.l ->> 'counterparty_branch_id')::uuid
    from jsonb_array_elements(v_rows) with ordinality as r(l, n);

  perform private.audit_event(p_company, 'post', 'journal_entries', v_entry, v_number,
    jsonb_build_object('source_type', p_source_type, 'source_id', p_source_id, 'entry_date', p_date,
                       'total', greatest(v_dr, v_cr), 'lines', jsonb_array_length(v_rows), 'rates', v_rates));
  return v_entry;
end $$;

-- ================================================================ private.reverse_journal
-- Posts the mirror of a posted entry on p_date (same accounts, branches, counterparty branches, currencies, amounts and
-- rates; sides swapped) and marks the original 'reversed'. year_close and opening entries are never reversed.
create or replace function private.reverse_journal(p_company uuid, p_entry uuid, p_date date, p_reason text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_e public.journal_entries%rowtype;
  v_reason text := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  v_lines jsonb;
  v_new uuid;
begin
  if v_reason is null or v_reason = '' or char_length(v_reason) > 400 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  select * into v_e from public.journal_entries e where e.company_id = p_company and e.id = p_entry for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_e.status <> 'posted' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_e.status)::text;
  end if;
  if v_e.source_type in ('year_close', 'opening') then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'source_type', 'code', 'not_reversible')))::text;
  end if;

  select jsonb_agg(jsonb_build_object(
           'account_id', l.account_id, 'branch_id', l.branch_id, 'currency', l.currency,
           'exchange_rate', l.exchange_rate, case when l.debit > 0 then 'credit' else 'debit' end, l.amount_currency,
           'party_type', l.party_type, 'party_id', l.party_id, 'memo', l.memo,
           'counterparty_branch_id', l.counterparty_branch_id) order by l.line_no)
    into v_lines
    from public.journal_lines l where l.company_id = p_company and l.entry_id = p_entry;

  v_new := private.post_journal(p_company, v_e.branch_id, p_date, 'reversal', p_entry,
                                left('عكس ' || v_e.number || ': ' || v_reason, 500), v_lines);

  update public.journal_entries e set status = 'reversed', updated_at = now(), updated_by = auth.uid()
   where e.company_id = p_company and e.id = p_entry;
  perform private.audit_event(p_company, 'reverse', 'journal_entries', p_entry, v_e.number,
    jsonb_build_object('reversal_id', v_new, 'reason', v_reason, 'date', p_date));
  return v_new;
end $$;

revoke execute on function private.post_journal(uuid, uuid, date, text, uuid, text, jsonb),
  private.reverse_journal(uuid, uuid, date, text) from public, anon, authenticated;

-- ================================================================ journal_save_draft
-- p_entry: {id?, branch_id, entry_date 'YYYY-MM-DD', description?, lines: [...] (post_journal line shape, 0..1000)}.
-- A draft may be incomplete or unbalanced; journal_post validates it fully. Checked here: the shape, accounts of the
-- company, the 3213 rule (C) and the 1155 rule (Task 7b: interbranch is the engine's), and the caller's scope over EVERY
-- branch of the entry -- old and new (B).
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
      end if;
    elsif coalesce(jsonb_typeof(v_line -> 'account_id'), 'null') <> 'null' then
      begin
        if jsonb_typeof(v_line -> 'account_id') <> 'string' then raise exception 'x'; end if;
        select * into v_acc from public.accounts a
         where a.company_id = p_company_id and a.id = (v_line ->> 'account_id')::uuid;
        if not found then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'not_found', 'line', v_i);
        elsif v_acc.system_key in ('current_year_earnings', 'interbranch') then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'system_only', 'line', v_i);
        elsif v_acc.is_group then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'group', 'line', v_i);
        elsif not v_acc.is_active then
          v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'inactive', 'line', v_i);
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid', 'line', v_i);
      end;
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_errors)::text;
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

  if v_id is null then
    v_id := gen_random_uuid();
    insert into public.journal_entries (id, company_id, branch_id, entry_date, status, source_type, source_id,
                                        description, draft_lines, created_by)
    values (v_id, p_company_id, v_branch, v_date, 'draft', 'manual', v_id, v_desc, v_lines, auth.uid());
  else
    update public.journal_entries e
       set branch_id = v_branch, entry_date = v_date, description = v_desc, draft_lines = v_lines,
           updated_at = now(), updated_by = auth.uid()
     where e.company_id = p_company_id and e.id = v_id;
  end if;

  return jsonb_build_object('id', v_id, 'status', 'draft');
end $$;

-- ================================================================ journal_post
-- Posts a manual draft through private.post_journal. Warnings: RATE_STALE for a foreign currency whose rate in force
-- at the posting instant is older than 24 hours.
create or replace function public.journal_post(p_company_id uuid, p_entry_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_e public.journal_entries%rowtype;
  v_b uuid;
  v_warnings jsonb := '[]'::jsonb;
  v_cur text;
  v_age int;
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  select * into v_e from public.journal_entries e where e.company_id = p_company_id and e.id = p_entry_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_e.status <> 'draft' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', v_e.status)::text;
  end if;
  -- every branch of the entry: its own and each line's (B); draft branch ids were validated by journal_save_draft
  for v_b in
    select v_e.branch_id
    union
    select (l ->> 'branch_id')::uuid from jsonb_array_elements(coalesce(v_e.draft_lines, '[]'::jsonb)) l
     where jsonb_typeof(l -> 'branch_id') = 'string'
  loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;

  perform private.post_journal(p_company_id, v_e.branch_id, v_e.entry_date, 'manual', v_e.id, v_e.description,
                               coalesce(v_e.draft_lines, '[]'::jsonb));

  select * into v_e from public.journal_entries e where e.company_id = p_company_id and e.id = p_entry_id;
  for v_cur in select distinct l.currency from public.journal_lines l
                where l.company_id = p_company_id and l.entry_id = p_entry_id and l.currency <> 'SDG' loop
    v_age := private.rate_age_minutes(p_company_id, v_cur, v_e.posted_at);
    if v_age > 1440 then
      v_warnings := v_warnings || jsonb_build_object('code', 'RATE_STALE',
                                    'detail', jsonb_build_object('currency', v_cur, 'age_minutes', v_age));
    end if;
  end loop;

  return jsonb_build_object('id', v_e.id, 'number', v_e.number, 'status', v_e.status, 'warnings', v_warnings);
end $$;

-- ================================================================ journal_reverse
-- Reverses a posted manual entry, dated today in the company's timezone. Automatic entries are cancelled through their
-- source document; year_close / opening entries are never reversed (I).
create or replace function public.journal_reverse(p_company_id uuid, p_entry_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_e public.journal_entries%rowtype;
  v_b uuid;
  v_today date;
  v_new uuid;
begin
  perform private.authorize(p_company_id, 'accounting.journal.post');

  select * into v_e from public.journal_entries e where e.company_id = p_company_id and e.id = p_entry_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  for v_b in
    select v_e.branch_id
    union
    select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = p_entry_id
  loop
    perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
  end loop;
  if v_e.source_type <> 'manual' then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'source_type', 'code', 'not_reversible')))::text;
  end if;

  select (now() at time zone c.timezone)::date into v_today from public.companies c where c.id = p_company_id;
  v_new := private.reverse_journal(p_company_id, p_entry_id, v_today, p_reason);

  return (select jsonb_build_object('id', e.id, 'number', e.number, 'status', e.status, 'reversal_of', e.reversal_of)
            from public.journal_entries e where e.company_id = p_company_id and e.id = v_new);
end $$;

-- ================================================================ fiscal_year_close
-- Amendment D. All periods of the year must be closed. One entry (source year_close, source_id = the year), dated the
-- year's last day, posted while the periods are closed, in two steps per branch:
--   (1) every revenue/expense account balance of the branch -> current_year_earnings (3213) of that branch;
--   (2) 3213 of the branch -> retained_earnings (3212) of that branch.
-- Each branch balances on its own in both steps, so the entry gains no inter-branch (1155) line (Task 7b).
-- A year without revenue/expense balances closes with no entry. Then the year is closed and the next year made to exist.
create or replace function public.fiscal_year_close(p_company_id uuid, p_year_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_y public.fiscal_years%rowtype;
  v_open int;
  v_cye uuid;
  v_re uuid;
  v_branch uuid;
  v_lines jsonb;
  v_entry uuid;
  v_next uuid;
begin
  perform private.authorize(p_company_id, 'accounting.period.close');

  select * into v_y from public.fiscal_years f where f.company_id = p_company_id and f.id = p_year_id for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  if v_y.status = 'closed' then
    raise exception using errcode = 'P0001', message = 'DOCUMENT_NOT_DRAFT', detail = jsonb_build_object('status', 'closed')::text;
  end if;
  -- lock order: year, then its periods by start_date (same order as any other closer)
  perform 1 from public.fiscal_periods p
   where p.company_id = p_company_id and p.fiscal_year_id = p_year_id order by p.start_date for update;
  select count(*)::int into v_open from public.fiscal_periods p
   where p.company_id = p_company_id and p.fiscal_year_id = p_year_id and p.status = 'open';
  if v_open > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'period', 'code', 'open', 'count', v_open)))::text;
  end if;

  select a.id into v_cye from public.accounts a where a.company_id = p_company_id and a.system_key = 'current_year_earnings';
  select a.id into v_re from public.accounts a where a.company_id = p_company_id and a.system_key = 'retained_earnings';

  -- b > 0: debit balance (expense side); nb > 0: the branch made a loss
  with bal as (
    select l.account_id, l.branch_id, sum(l.debit) - sum(l.credit) as b
      from public.journal_lines l
      join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
     where l.company_id = p_company_id and l.entry_date between v_y.start_date and v_y.end_date
       and a.type in ('revenue', 'expense')
     group by l.account_id, l.branch_id
    having sum(l.debit) - sum(l.credit) <> 0),
  br as (
    select bal.branch_id, sum(bal.b) as nb from bal group by bal.branch_id having sum(bal.b) <> 0),
  x as (
    select 1 as step, bal.branch_id, bal.account_id,
           jsonb_build_object('account_id', bal.account_id, 'branch_id', bal.branch_id,
                              case when bal.b > 0 then 'credit' else 'debit' end, abs(bal.b)) as l
      from bal
    union all
    select 2, br.branch_id, v_cye,
           jsonb_build_object('account_id', v_cye, 'branch_id', br.branch_id,
                              case when br.nb > 0 then 'debit' else 'credit' end, abs(br.nb))
      from br
    union all
    select 3, br.branch_id, v_cye,
           jsonb_build_object('account_id', v_cye, 'branch_id', br.branch_id,
                              case when br.nb > 0 then 'credit' else 'debit' end, abs(br.nb))
      from br
    union all
    select 4, br.branch_id, v_re,
           jsonb_build_object('account_id', v_re, 'branch_id', br.branch_id,
                              case when br.nb > 0 then 'debit' else 'credit' end, abs(br.nb))
      from br)
  select jsonb_agg(x.l || jsonb_build_object('currency', 'SDG', 'exchange_rate', 1, 'memo', 'إقفال السنة')
                   order by x.step, x.branch_id, x.account_id)
    into v_lines from x;

  if v_lines is not null then
    select b.id into v_branch from public.branches b
     where b.company_id = p_company_id order by b.is_active desc, b.created_at, b.id limit 1;
    v_entry := private.post_journal(p_company_id, v_branch, v_y.end_date, 'year_close', p_year_id,
                                    'إقفال السنة المالية ' || extract(year from v_y.start_date)::text, v_lines);
  end if;

  update public.fiscal_years f set status = 'closed', updated_at = now(), updated_by = auth.uid()
   where f.company_id = p_company_id and f.id = p_year_id;
  v_next := private.ensure_fiscal_year(p_company_id, v_y.end_date + 1);

  perform private.audit_event(p_company_id, 'year_close', 'fiscal_years', p_year_id, null,
    jsonb_build_object('entry_id', v_entry, 'next_year_id', v_next));
  return jsonb_build_object('id', p_year_id, 'status', 'closed', 'entry_id', v_entry, 'next_year_id', v_next);
end $$;

revoke execute on function public.journal_save_draft(uuid, jsonb), public.journal_post(uuid, uuid),
  public.journal_reverse(uuid, uuid, text), public.fiscal_year_close(uuid, uuid) from public, anon;
grant execute on function public.journal_save_draft(uuid, jsonb), public.journal_post(uuid, uuid),
  public.journal_reverse(uuid, uuid, text), public.fiscal_year_close(uuid, uuid) to authenticated;
