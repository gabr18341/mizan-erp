-- T002 Task 6: taxes and opening balances (PRD 02 §7-8, TRD 03 §4 / §10-11, database.md §2).
-- Adds public.taxes, the RPCs tax_upsert / opening_balances_validate / opening_balances_apply, private.compute_tax and the
-- row validator private.opening_rows shared by the two opening RPCs, and the rate-limit rule of opening_balances_apply.
-- Decisions (controller amendments A-G of Task 6):
--  A. No tax rows are seeded (the owner's accountant enters the rates). taxes.account_out / account_in are optional;
--     null means the system key mapping: 'tax_output' (2131) for sales, 'tax_input' (1154) for purchases.
--  B. Opening balances that do not balance end in 3214 (key opening_balance). apply returns
--     {entry_id, entry_date, number, lines, difference, warnings}; warnings holds {code:'OPENING_NOT_ZERO', balance, side}
--     whenever the company's balance of 3214 (SDG, debit - credit; side = its sign) is not zero after the apply.
--     validate returns the same warning as it would be after an apply, plus `difference` (debits - credits of the rows).
--  C. A row may name a branch (code or id; default = the main branch, code MAIN first). The 3214 balancing line is written
--     per branch, so every branch balances within the entry. Every named branch must be in the caller's scope.
--  D. One posted entry per company and fiscal year through private.post_journal (source 'opening', source_id = the fiscal
--     year; a second apply => the engine's DUPLICATE). Rows on group, inactive or foreign accounts, on 3213 or on 3214
--     itself are row errors {row, field, code}; so is 1155 (interbranch, Task 7b): each branch already balances
--     through its own 3214 line, so an opening entry never gains inter-branch lines. USD rows carry the USD amount
--     and an exchange_rate; one rate per currency per document: a row with another USD rate is a row error. Party
--     fields pass through to the lines.
--  E. The entry date is the first day of the company's current fiscal year (company time zone); a closed period =>
--     PERIOD_CLOSED from the engine, as is.
--  F. compute_tax: inclusive net = round_money(amount / (1 + rate / 100)), tax = amount - net; exclusive net = amount,
--     tax = round_money(amount x rate / 100).
--  G. opening_balances_apply is limited to 10 calls per hour per company, the values of import_*_apply (TRD 07 §1.3).
-- Row format: {account_code | account_id, debit | credit (in the row currency), currency? (default the account's),
--  exchange_rate? (required for USD), branch? (code or id; a cash box / bank account row defaults to the box's branch and
--  may name no other: branch/cash_box_branch, final review I4), party_type?, party_id?, memo?}.
-- Engine limit: post_journal takes at most 1000 lines per entry, so rows + the 3214 lines (one per unbalanced branch) may
-- not exceed 1000: VALIDATION_FAILED {field: rows, code: too_many_lines, max} from validate and apply alike (more than
-- 1000 rows is refused up front; otherwise max = 1000 - the 3214 lines this payload needs).

-- ================================================================ taxes
create table public.taxes (
  id           uuid primary key default gen_random_uuid(),
  company_id   uuid not null references public.companies (id) on delete restrict,
  name_ar      text not null check (btrim(name_ar) <> '' and char_length(name_ar) <= 120),
  rate         numeric(7, 4) not null check (rate >= 0 and rate <= 100),
  is_inclusive boolean not null default false,
  account_out  uuid,   -- output tax account; null = the 'tax_output' mapping
  account_in   uuid,   -- input tax account; null = the 'tax_input' mapping
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  created_by   uuid,
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  unique (company_id, id),
  foreign key (company_id, account_out) references public.accounts (company_id, id) on delete restrict,
  foreign key (company_id, account_in) references public.accounts (company_id, id) on delete restrict
);
create index taxes_account_out_idx on public.taxes (company_id, account_out);
create index taxes_account_in_idx on public.taxes (company_id, account_in);

alter table public.taxes enable row level security;
alter table public.taxes force row level security;
revoke all on public.taxes from public, anon, authenticated;
grant select on public.taxes to authenticated;
create policy taxes_select on public.taxes
  for select to authenticated using ((select private.is_member(company_id)));
create trigger audit_taxes after insert or update or delete on public.taxes
  for each row execute function private.audit_trigger();

-- ================================================================ private.compute_tax
-- (net, tax) of an amount at a rate (0..100, percent). Inclusive: the amount contains the tax, net is rounded and tax is
-- the rest, so net + tax is always the amount. Exclusive: the amount is the net and the tax is rounded on top of it.
create or replace function private.compute_tax(p_amount numeric, p_rate numeric, p_inclusive boolean)
returns table (net numeric, tax numeric)
language plpgsql immutable set search_path = ''
as $$
declare
  v_net numeric;
begin
  if p_amount is null or p_rate is null or p_inclusive is null or p_rate < 0 or p_rate > 100 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'tax', 'code', 'invalid')))::text;
  end if;
  if p_inclusive then
    v_net := private.round_money(p_amount / (1 + p_rate / 100));
    return query select v_net, p_amount - v_net;
  else
    return query select p_amount, private.round_money(p_amount * p_rate / 100);
  end if;
end $$;
revoke execute on function private.compute_tax(numeric, numeric, boolean) from public, anon, authenticated;

-- ================================================================ tax_upsert
-- p_tax: {id?, name_ar, rate (0..100, at most 4 decimals), is_inclusive?, account_out?, account_in?, is_active?}.
-- Create: name_ar and rate required. Update (id): only the keys present change; an account key set to json null clears it.
-- An account must be an active leaf SDG account of the company: a liability for account_out, an asset for account_in,
-- not a cash box / bank account, and no system account other than tax_output (account_out) / tax_input (account_in)
-- (not_allowed).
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
    elsif v_acc.currency <> 'SDG' or v_acc.type <> v_type or v_box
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
    insert into public.taxes (company_id, name_ar, rate, is_inclusive, account_out, account_in, is_active, created_by, updated_by)
    values (p_company_id, v_name, v_rate, coalesce(v_incl, false), v_out, v_in, coalesce(v_active, true), auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.taxes t
       set name_ar = coalesce(v_name, t.name_ar),
           rate = coalesce(v_rate, t.rate),
           is_inclusive = coalesce(v_incl, t.is_inclusive),
           account_out = case when p_tax ? 'account_out' then v_out else t.account_out end,
           account_in = case when p_tax ? 'account_in' then v_in else t.account_in end,
           is_active = coalesce(v_active, t.is_active),
           updated_at = now(), updated_by = auth.uid()
     where t.company_id = p_company_id and t.id = v_id;
  end if;

  return jsonb_build_object('id', v_id);
end $$;

revoke execute on function public.tax_upsert(uuid, jsonb) from public, anon;
grant execute on function public.tax_upsert(uuid, jsonb) to authenticated;

-- ================================================================ private.opening_rows
-- Validates and normalizes the opening rows of a company. Raises VALIDATION_FAILED for the shape of the list itself
-- (rows invalid / too_many_lines for more than 1000 rows). Otherwise returns {errors:[{row, field, code}], lines, branches, net, rows, opening_account_id}:
--  * errors: per row (1-based) and field; a row with no error becomes a line for post_journal; errors without a row
--    (rows:too_many_lines) concern the whole list. One USD rate per document: the first USD rate seen wins.
--  * lines: the post_journal lines (rows first, then the 3214 line of every branch whose rows do not balance, in SDG).
--    Empty of balancing lines while errors exist.
--  * branches: every distinct branch the rows resolved to (the caller authorizes each of them).
--  * net: debits - credits of the rows in SDG (positive: 3214 is credited).
-- Amounts are rounded exactly as the engine does (private.round_money(amount x rate)), so each branch balances to the cent.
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
      if v_acc.is_group then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'group');
      elsif not v_acc.is_active then
        v_errors := v_errors || jsonb_build_object('row', v_i, 'field', 'account', 'code', 'inactive');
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

-- ================================================================ opening_balances_validate
-- Returns {valid, errors:[{row, field, code}], entry_date, fiscal_year_pending, rows, difference, already_applied, warnings}.
-- Writes nothing (the fiscal year is looked up, not created).
-- difference (debits - credits of the rows) and warnings (OPENING_NOT_ZERO with the would-be balance of 3214) are given
-- only when there are no errors. A branch outside the caller's scope raises BRANCH_OUT_OF_SCOPE.
create or replace function public.opening_balances_validate(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_res jsonb;
  v_errors jsonb;
  v_bid uuid;
  v_tz text;
  v_fy uuid;
  v_date date;
  v_today date;
  v_pending boolean := false;
  v_net numeric;
  v_bal numeric;
  v_warn jsonb := '[]'::jsonb;
begin
  perform private.authorize(p_company_id, 'accounting.opening', null, false);
  v_res := private.opening_rows(p_company_id, p_rows);
  for v_bid in select (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'accounting.opening', v_bid, false);
  end loop;
  v_errors := v_res -> 'errors';

  -- the fiscal year is only looked up, never created here. When there is none yet and today falls in the calendar year
  -- right after the latest one, apply will create it (ensure_fiscal_year): the result says so with fiscal_year_pending.
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_today := (now() at time zone v_tz)::date;
  select f.id, f.start_date into v_fy, v_date from public.fiscal_years f
   where f.company_id = p_company_id and f.start_date <= v_today and f.end_date >= v_today;
  if v_fy is null then
    if exists (select 1 from public.fiscal_years f where f.company_id = p_company_id
               having max(f.end_date) = make_date(extract(year from v_today)::int - 1, 12, 31)) then
      v_pending := true;
      v_date := make_date(extract(year from v_today)::int, 1, 1);
    else
      v_errors := v_errors || jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period');
    end if;
  end if;

  v_net := (v_res ->> 'net')::numeric;
  if jsonb_array_length(v_errors) = 0 then
    select coalesce(sum(l.debit - l.credit), 0) - v_net into v_bal
      from public.journal_lines l
     where l.company_id = p_company_id and l.account_id = (v_res ->> 'opening_account_id')::uuid;
    if v_bal <> 0 then
      v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_NOT_ZERO', 'balance', v_bal,
                                                     'side', case when v_bal > 0 then 'debit' else 'credit' end));
    end if;
  end if;

  return jsonb_build_object(
    'valid', jsonb_array_length(v_errors) = 0,
    'errors', v_errors,
    'entry_date', v_date,
    'fiscal_year_pending', v_pending,
    'rows', (v_res ->> 'rows')::int,
    'difference', case when jsonb_array_length(v_errors) = 0 then v_net end,
    'already_applied', v_fy is not null and exists (
      select 1 from public.journal_entries e
       where e.company_id = p_company_id and e.source_type = 'opening' and e.source_id = v_fy and e.status = 'posted'),
    'warnings', v_warn);
end $$;

revoke execute on function public.opening_balances_validate(uuid, jsonb) from public, anon;
grant execute on function public.opening_balances_validate(uuid, jsonb) to authenticated;

-- ================================================================ opening_balances_apply
-- Posts the rows as ONE entry (source 'opening', source_id = the current fiscal year, dated its first day) through
-- private.post_journal. Any row error => VALIDATION_FAILED {errors:[{row, field, code}]} and nothing is written. The
-- engine's DUPLICATE (a second apply for the year) and PERIOD_CLOSED are surfaced as is. The entry header takes the
-- branch of the first row. Returns {entry_id, entry_date, number, lines, difference, warnings}.
create or replace function public.opening_balances_apply(p_company_id uuid, p_rows jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_res jsonb;
  v_bid uuid;
  v_tz text;
  v_fy uuid;
  v_date date;
  v_net numeric;
  v_bal numeric;
  v_entry uuid;
  v_number text;
  v_warn jsonb := '[]'::jsonb;
begin
  perform private.authorize(p_company_id, 'accounting.opening');
  perform private.hit('c:' || p_company_id::text || ':opening_balances_apply', 10, 3600);

  v_res := private.opening_rows(p_company_id, p_rows);
  for v_bid in select (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'accounting.opening', v_bid);
  end loop;
  if jsonb_array_length(v_res -> 'errors') > 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', v_res -> 'errors')::text;
  end if;

  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_fy := private.ensure_fiscal_year(p_company_id, (now() at time zone v_tz)::date);
  if v_fy is null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'fiscal_year', 'code', 'no_fiscal_period')))::text;
  end if;
  select f.start_date into v_date from public.fiscal_years f where f.company_id = p_company_id and f.id = v_fy;

  v_entry := private.post_journal(p_company_id, (v_res -> 'lines' -> 0 ->> 'branch_id')::uuid, v_date, 'opening', v_fy,
                                  'الأرصدة الافتتاحية', v_res -> 'lines');
  select e.number into v_number from public.journal_entries e where e.company_id = p_company_id and e.id = v_entry;

  v_net := (v_res ->> 'net')::numeric;
  select coalesce(sum(l.debit - l.credit), 0) into v_bal
    from public.journal_lines l
   where l.company_id = p_company_id and l.account_id = (v_res ->> 'opening_account_id')::uuid;
  if v_bal <> 0 then
    v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_NOT_ZERO', 'balance', v_bal,
                                                   'side', case when v_bal > 0 then 'debit' else 'credit' end));
  end if;

  perform private.audit_event(p_company_id, 'opening_apply', 'journal_entries', v_entry, v_number,
    jsonb_build_object('fiscal_year_id', v_fy, 'entry_date', v_date, 'rows', (v_res ->> 'rows')::int,
                       'difference', v_net, 'opening_balance', v_bal));

  return jsonb_build_object('entry_id', v_entry, 'entry_date', v_date, 'number', v_number,
                            'lines', jsonb_array_length(v_res -> 'lines'), 'difference', v_net, 'warnings', v_warn);
end $$;

revoke execute on function public.opening_balances_apply(uuid, jsonb) from public, anon;
grant execute on function public.opening_balances_apply(uuid, jsonb) to authenticated;

-- ================================================================ rate-limit rule (G)
-- Same values as 'rpc:import_*_apply' (TRD 07 §1.3). The RPC applies it itself (private.hit, company key).
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds)
values ('rpc:opening_balances_apply', 'company', 10, 3600)
on conflict (scope) do nothing;
