-- T002 follow-up B: opening balances imported in several batches (more than ~1000 lines) + the owner's undo.
-- Signatures of opening_balances_validate / opening_balances_apply are unchanged; p_rows may now also be an object:
--   p_rows = [ ... ]                                                       => exactly as before (one entry, source_id = year)
--   p_rows = {import_id: uuid, batch_no: int, batch_count: int, rows: [...]} => batch mode
-- (an object with none of these four keys is still "not an array": rows/invalid, as before).
-- Batch mode:
--  * shape: import_id uuid string, batch_count integer 1..50, batch_no integer 1..batch_count, rows a non-empty array;
--    otherwise VALIDATION_FAILED {field: import_id | batch_no | batch_count | rows, code: invalid}.
--  * every batch is its own balanced entry (source 'opening', dated the first day of the year, its own 3214 line per
--    unbalanced branch), within the engine's 1000-line cap (rows/too_many_lines as before). source_id of a batch entry is
--    md5(import_id:batch_no)::uuid (unique per batch; the legacy entry keeps source_id = the fiscal year).
--  * batches of one import are applied in order: batch_no must be the next one, else
--    VALIDATION_FAILED {field: batch_no, code: out_of_order, expected: n}.
--  * replay: an applied batch_no of the import, by the same user, with the same rows (row count + md5 of the canonical
--    jsonb text of `rows`) returns the stored original result + "replayed": true, writing nothing (no entry, no state row,
--    no audit event, no rate-limit hit). Other rows => {import_id, conflict}; another batch_count than the import's =>
--    {batch_count, conflict}; another user, or an undone import => {import_id, conflict}.
--  * one opening import per company and fiscal year: posted opening entries of the year that are not this import's
--    (another import, or a legacy single apply) => DUPLICATE {field: source_id}, the refusal a second legacy apply gets
--    from the engine. The legacy array path now also refuses when batch entries exist (same DUPLICATE).
--  * result: the legacy result + import {import_id, batch_no, batch_count, complete}. OPENING_NOT_ZERO (the company's
--    3214 balance, as before) is reported only by the last batch; earlier batches report
--    {code: OPENING_INCOMPLETE, applied, batch_count} instead.
--  * rate limit: the company key of opening_balances_apply is hit by the legacy path (as before) and by batch 1 of an
--    import only; later batches are bounded by batch_count <= 50 and the in-order rule, so a 20-batch import is not
--    stopped by the 10-per-hour limit.
--  * concurrency: apply and undo take the per-company transaction advisory lock 'opening:<company>' before reading the
--    import state, so two simultaneous calls cannot both pass the "next batch" / "already applied" checks.
-- opening_balances_validate takes the same object, validates that batch's rows without writing and adds
--  import {import_id, batch_no, batch_count, applied, expected, state: next | replay | out_of_order, opening_balance (the
--  company's 3214 balance now)}. out_of_order is not
--  an error in validate: the app validates every batch before applying the first. Conflicts are errors as in apply;
--  already_applied = posted opening entries of the year that are not this import's.
-- New table public.opening_import_batches: the import state, written only by these definer functions; select for members
--  with accounting.opening. Undo keeps the rows and stamps undone_at / undone_by.
-- New RPC opening_balances_undo(p_company_id, p_reason): owner only (fiscal_period_reopen's mechanism and reason rule),
--  writable company, rate-limited (company, 10 per hour). Reverses every posted opening entry of the current fiscal year,
--  dated the opening date (PERIOD_CLOSED when that period is closed), then marks the import state undone; one
--  'opening_undo' audit event. The engine's reverse_journal gains p_allow_opening (default false): only this RPC passes
--  true; journal_reverse refuses non-manual entries before ever calling the engine, so it still refuses opening entries.

-- ================================================================ opening_import_batches
create table public.opening_import_batches (
  company_id     uuid not null references public.companies (id) on delete restrict,
  fiscal_year_id uuid not null,
  import_id      uuid not null,
  batch_no       int not null check (batch_no between 1 and 50),
  batch_count    int not null check (batch_count between 1 and 50),
  row_count      int not null check (row_count between 1 and 1000),
  rows_md5       text not null check (rows_md5 ~ '^[0-9a-f]{32}$'),
  entry_id       uuid not null,
  result         jsonb not null,          -- the apply result returned again by a replay
  created_by     uuid not null,
  created_at     timestamptz not null default now(),
  undone_at      timestamptz,
  undone_by      uuid,
  primary key (company_id, import_id, batch_no),
  check (batch_no <= batch_count),
  check ((undone_at is null) = (undone_by is null)),
  foreign key (company_id, fiscal_year_id) references public.fiscal_years (company_id, id) on delete restrict,
  foreign key (company_id, entry_id) references public.journal_entries (company_id, id) on delete restrict
);
create index opening_import_batches_year_idx on public.opening_import_batches (company_id, fiscal_year_id);
create unique index opening_import_batches_entry_uq on public.opening_import_batches (company_id, entry_id);

alter table public.opening_import_batches enable row level security;
alter table public.opening_import_batches force row level security;
revoke all on public.opening_import_batches from public, anon, authenticated;
grant select on public.opening_import_batches to authenticated;
-- the import state is part of the opening-balances screen: members who may import opening balances
create policy opening_import_batches_select on public.opening_import_batches
  for select to authenticated using ((select private.has_permission(company_id, 'accounting.opening')));

create trigger audit_opening_import_batches after insert or update or delete on public.opening_import_batches
  for each row execute function private.audit_trigger();

-- ================================================================ private.reverse_journal
-- Body of 20261215000004 (no later migration redefines it); the only change (T002B): p_allow_opening. With true, an
-- 'opening' entry may be reversed; only opening_balances_undo passes it. year_close entries are never reversed.
-- A new parameter needs a drop (create or replace would add an overload and make 4-argument calls ambiguous).
drop function private.reverse_journal(uuid, uuid, date, text);
create function private.reverse_journal(p_company uuid, p_entry uuid, p_date date, p_reason text,
                                        p_allow_opening boolean default false)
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
  if v_e.source_type = 'year_close'
     or (v_e.source_type = 'opening' and not coalesce(p_allow_opening, false)) then   -- T002B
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

revoke execute on function private.reverse_journal(uuid, uuid, date, text, boolean) from public, anon, authenticated;

-- ================================================================ opening_balances_validate
-- Body of 20261215000006 (not redefined since); changes marked T002B: the batch form, already_applied over every posted
-- opening entry of the year (not only source_id = the year), the import block.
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
  v_end date;
  v_today date;
  v_pending boolean := false;
  v_net numeric;
  v_bal numeric;
  v_warn jsonb := '[]'::jsonb;
  -- T002B
  v_batch boolean := jsonb_typeof(p_rows) = 'object'
                     and (p_rows ? 'import_id' or p_rows ? 'batch_no' or p_rows ? 'batch_count' or p_rows ? 'rows');
  v_shape jsonb := '[]'::jsonb;
  v_rows jsonb := p_rows;
  v_import uuid;
  v_no int;
  v_count int;
  v_prev public.opening_import_batches%rowtype;
  v_first public.opening_import_batches%rowtype;
  v_applied int := 0;
  v_state text;
  v_mine uuid[] := '{}';
  v_conflict jsonb := '[]'::jsonb;
begin
  perform private.authorize(p_company_id, 'accounting.opening', null, false);

  -- T002B: the batch form's shape
  if v_batch then
    begin
      if jsonb_typeof(p_rows -> 'import_id') is distinct from 'string' then raise exception 'x'; end if;
      v_import := (p_rows ->> 'import_id')::uuid;
    exception when others then
      v_shape := v_shape || jsonb_build_object('field', 'import_id', 'code', 'invalid');
    end;
    if jsonb_typeof(p_rows -> 'batch_count') is not distinct from 'number'
       and (p_rows ->> 'batch_count')::numeric between 1 and 50
       and (p_rows ->> 'batch_count')::numeric = trunc((p_rows ->> 'batch_count')::numeric) then
      v_count := (p_rows ->> 'batch_count')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_count', 'code', 'invalid');
    end if;
    if jsonb_typeof(p_rows -> 'batch_no') is not distinct from 'number'
       and (p_rows ->> 'batch_no')::numeric between 1 and coalesce(v_count, 50)
       and (p_rows ->> 'batch_no')::numeric = trunc((p_rows ->> 'batch_no')::numeric) then
      v_no := (p_rows ->> 'batch_no')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_no', 'code', 'invalid');
    end if;
    v_rows := p_rows -> 'rows';
    if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
      v_shape := v_shape || jsonb_build_object('field', 'rows', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_shape) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_shape)::text;
    end if;
  end if;

  v_res := private.opening_rows(p_company_id, v_rows);
  for v_bid in select (e #>> '{}')::uuid from jsonb_array_elements(v_res -> 'branches') e loop
    perform private.authorize(p_company_id, 'accounting.opening', v_bid, false);
  end loop;
  v_errors := v_res -> 'errors';

  -- the fiscal year is only looked up, never created here. When there is none yet and today falls in the calendar year
  -- right after the latest one, apply will create it (ensure_fiscal_year): the result says so with fiscal_year_pending.
  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  v_today := (now() at time zone v_tz)::date;
  select f.id, f.start_date, f.end_date into v_fy, v_date, v_end from public.fiscal_years f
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

  -- T002B: the state of the import (read only)
  if v_batch then
    select * into v_first from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import order by b.batch_no limit 1;
    if found then
      if v_first.undone_at is not null or v_first.created_by is distinct from auth.uid()
         or v_first.fiscal_year_id is distinct from v_fy then
        v_conflict := v_conflict || jsonb_build_object('field', 'import_id', 'code', 'conflict');
      elsif v_first.batch_count <> v_count then
        v_conflict := v_conflict || jsonb_build_object('field', 'batch_count', 'code', 'conflict');
      end if;
      select count(*)::int, coalesce(array_agg(b.entry_id), '{}') into v_applied, v_mine
        from public.opening_import_batches b
       where b.company_id = p_company_id and b.import_id = v_import and b.undone_at is null;
    end if;
    select * into v_prev from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import and b.batch_no = v_no;
    if found and jsonb_array_length(v_conflict) = 0 then
      if v_prev.row_count <> jsonb_array_length(v_rows) or v_prev.rows_md5 <> md5(v_rows::text) then
        v_conflict := v_conflict || jsonb_build_object('field', 'import_id', 'code', 'conflict');
      end if;
      v_state := 'replay';
    elsif v_no = v_applied + 1 then
      v_state := 'next';
    else
      v_state := 'out_of_order';
    end if;
    v_errors := v_errors || v_conflict;
  end if;

  v_net := (v_res ->> 'net')::numeric;
  if jsonb_array_length(v_errors) = 0 and (not v_batch or (v_state = 'next' and v_no = v_count)) then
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
    -- T002B: every posted opening entry of the year counts, except the entries of this import
    'already_applied', v_fy is not null and exists (
      select 1 from public.journal_entries e
       where e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
         and e.entry_date between v_date and v_end and not (e.id = any (v_mine))),
    'warnings', v_warn)
    || case when v_batch then jsonb_build_object('import', jsonb_build_object(
         'import_id', v_import, 'batch_no', v_no, 'batch_count', v_count, 'applied', v_applied,
         'expected', v_applied + 1, 'state', v_state,
         -- the company's balance of 3214 now: the app adds up every batch's difference and shows the would-be
         -- OPENING_NOT_ZERO before applying, as the single-entry check did. Returned in the batch form only (the
         -- array result is unchanged) and also when the rows have errors or the import conflicts: it is the same
         -- company-wide figure the OPENING_NOT_ZERO warning (balance - difference) already gives any caller who
         -- passed authorize(accounting.opening) above, so nothing new is revealed.
         'opening_balance', (select coalesce(sum(l.debit - l.credit), 0) from public.journal_lines l
                              where l.company_id = p_company_id
                                and l.account_id = (v_res ->> 'opening_account_id')::uuid)))
       else '{}'::jsonb end;
end $$;

revoke execute on function public.opening_balances_validate(uuid, jsonb) from public, anon;
grant execute on function public.opening_balances_validate(uuid, jsonb) to authenticated;

-- ================================================================ opening_balances_apply
-- Body of 20261215000006 (not redefined since); changes marked T002B (see the header). Legacy array: one entry, source_id
-- = the fiscal year, result {entry_id, entry_date, number, lines, difference, warnings}, as before.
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
  v_end date;
  v_net numeric;
  v_bal numeric;
  v_entry uuid;
  v_number text;
  v_warn jsonb := '[]'::jsonb;
  -- T002B
  v_batch boolean := jsonb_typeof(p_rows) = 'object'
                     and (p_rows ? 'import_id' or p_rows ? 'batch_no' or p_rows ? 'batch_count' or p_rows ? 'rows');
  v_shape jsonb := '[]'::jsonb;
  v_rows jsonb := p_rows;
  v_import uuid;
  v_no int;
  v_count int;
  v_md5 text;
  v_prev public.opening_import_batches%rowtype;
  v_first public.opening_import_batches%rowtype;
  v_applied int := 0;
  v_result jsonb;
begin
  perform private.authorize(p_company_id, 'accounting.opening');

  if not v_batch then
    perform private.hit('c:' || p_company_id::text || ':opening_balances_apply', 10, 3600);
  else
    -- T002B: the batch form's shape (same rules as opening_balances_validate)
    begin
      if jsonb_typeof(p_rows -> 'import_id') is distinct from 'string' then raise exception 'x'; end if;
      v_import := (p_rows ->> 'import_id')::uuid;
    exception when others then
      v_shape := v_shape || jsonb_build_object('field', 'import_id', 'code', 'invalid');
    end;
    if jsonb_typeof(p_rows -> 'batch_count') is not distinct from 'number'
       and (p_rows ->> 'batch_count')::numeric between 1 and 50
       and (p_rows ->> 'batch_count')::numeric = trunc((p_rows ->> 'batch_count')::numeric) then
      v_count := (p_rows ->> 'batch_count')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_count', 'code', 'invalid');
    end if;
    if jsonb_typeof(p_rows -> 'batch_no') is not distinct from 'number'
       and (p_rows ->> 'batch_no')::numeric between 1 and coalesce(v_count, 50)
       and (p_rows ->> 'batch_no')::numeric = trunc((p_rows ->> 'batch_no')::numeric) then
      v_no := (p_rows ->> 'batch_no')::int;
    else
      v_shape := v_shape || jsonb_build_object('field', 'batch_no', 'code', 'invalid');
    end if;
    v_rows := p_rows -> 'rows';
    if jsonb_typeof(v_rows) is distinct from 'array' or jsonb_array_length(v_rows) = 0 then
      v_shape := v_shape || jsonb_build_object('field', 'rows', 'code', 'invalid');
    end if;
    if jsonb_array_length(v_shape) > 0 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', v_shape)::text;
    end if;
    v_md5 := md5(v_rows::text);   -- jsonb text is canonical (key order, spacing)
  end if;

  -- T002B: one opening import at a time per company (apply and undo)
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

  if v_batch then
    -- T002B: the import so far (any batch, undone or not)
    select * into v_first from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import order by b.batch_no limit 1;
    if found then
      if v_first.undone_at is not null or v_first.created_by is distinct from auth.uid() then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'import_id', 'code', 'conflict')))::text;
      elsif v_first.batch_count <> v_count then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'batch_count', 'code', 'conflict')))::text;
      end if;
    end if;

    -- T002B: replay of an applied batch
    select * into v_prev from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import and b.batch_no = v_no;
    if found then
      if v_prev.row_count <> jsonb_array_length(v_rows) or v_prev.rows_md5 <> v_md5 then
        raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
          detail = jsonb_build_object('errors', jsonb_build_array(
            jsonb_build_object('field', 'import_id', 'code', 'conflict')))::text;
      end if;
      -- the caller's scope over the stored entry's branches, as the first apply required
      for v_bid in select distinct l.branch_id from public.journal_lines l
                    where l.company_id = p_company_id and l.entry_id = v_prev.entry_id loop
        perform private.authorize(p_company_id, 'accounting.opening', v_bid);
      end loop;
      return v_prev.result || jsonb_build_object('replayed', true);
    end if;

    select count(*)::int into v_applied from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import;
    if v_no <> v_applied + 1 then
      raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
        detail = jsonb_build_object('errors', jsonb_build_array(
          jsonb_build_object('field', 'batch_no', 'code', 'out_of_order', 'expected', v_applied + 1)))::text;
    end if;
    if v_no = 1 then
      perform private.hit('c:' || p_company_id::text || ':opening_balances_apply', 10, 3600);
    end if;
  end if;

  v_res := private.opening_rows(p_company_id, v_rows);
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
  select f.start_date, f.end_date into v_date, v_end from public.fiscal_years f where f.company_id = p_company_id and f.id = v_fy;

  -- T002B: one opening per year: posted opening entries of the year other than this import's => the engine's DUPLICATE
  if v_batch and v_first.fiscal_year_id is not null and v_first.fiscal_year_id <> v_fy then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'import_id', 'code', 'conflict')))::text;
  end if;
  if exists (select 1 from public.journal_entries e
              where e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
                and e.entry_date between v_date and v_end
                and not (v_batch and exists (select 1 from public.opening_import_batches b
                                              where b.company_id = p_company_id and b.import_id = v_import
                                                and b.entry_id = e.id and b.undone_at is null))) then
    raise exception using errcode = 'P0001', message = 'DUPLICATE', detail = jsonb_build_object('field', 'source_id')::text;
  end if;

  v_entry := private.post_journal(p_company_id, (v_res -> 'lines' -> 0 ->> 'branch_id')::uuid, v_date, 'opening',
                                  case when v_batch then md5(v_import::text || ':' || v_no)::uuid else v_fy end,   -- T002B
                                  case when v_batch and v_count > 1
                                       then 'الأرصدة الافتتاحية — الدفعة ' || v_no || ' من ' || v_count
                                       else 'الأرصدة الافتتاحية' end,
                                  v_res -> 'lines');
  select e.number into v_number from public.journal_entries e where e.company_id = p_company_id and e.id = v_entry;

  v_net := (v_res ->> 'net')::numeric;
  select coalesce(sum(l.debit - l.credit), 0) into v_bal
    from public.journal_lines l
   where l.company_id = p_company_id and l.account_id = (v_res ->> 'opening_account_id')::uuid;
  if v_batch and v_no < v_count then
    -- T002B: the import is not complete; the 3214 warning waits for the last batch
    v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_INCOMPLETE', 'applied', v_no, 'batch_count', v_count));
  elsif v_bal <> 0 then
    v_warn := jsonb_build_array(jsonb_build_object('code', 'OPENING_NOT_ZERO', 'balance', v_bal,
                                                   'side', case when v_bal > 0 then 'debit' else 'credit' end));
  end if;

  perform private.audit_event(p_company_id, 'opening_apply', 'journal_entries', v_entry, v_number,
    jsonb_build_object('fiscal_year_id', v_fy, 'entry_date', v_date, 'rows', (v_res ->> 'rows')::int,
                       'difference', v_net, 'opening_balance', v_bal)
    || case when v_batch then jsonb_build_object('import_id', v_import, 'batch_no', v_no, 'batch_count', v_count)
            else '{}'::jsonb end);

  v_result := jsonb_build_object('entry_id', v_entry, 'entry_date', v_date, 'number', v_number,
                                 'lines', jsonb_array_length(v_res -> 'lines'), 'difference', v_net, 'warnings', v_warn);
  if v_batch then
    v_result := v_result || jsonb_build_object('import', jsonb_build_object(
      'import_id', v_import, 'batch_no', v_no, 'batch_count', v_count, 'complete', v_no = v_count));
    insert into public.opening_import_batches (company_id, fiscal_year_id, import_id, batch_no, batch_count, row_count,
                                               rows_md5, entry_id, result, created_by)
    values (p_company_id, v_fy, v_import, v_no, v_count, jsonb_array_length(v_rows), v_md5, v_entry, v_result, auth.uid());
  end if;
  return v_result;
end $$;

revoke execute on function public.opening_balances_apply(uuid, jsonb) from public, anon;
grant execute on function public.opening_balances_apply(uuid, jsonb) to authenticated;

-- ================================================================ opening_balances_undo
-- Owner only. Reverses every posted opening entry of the current fiscal year (batches and legacy alike) on its own
-- date through the engine, marks the import state undone and writes one 'opening_undo' event.
-- Returns {reversed, entry_ids}. Errors: INSUFFICIENT_PERMISSION {permission: owner}, VALIDATION_FAILED reason/invalid,
-- VALIDATION_FAILED opening/nothing_to_undo, PERIOD_CLOSED (the engine), SUBSCRIPTION_READ_ONLY, RATE_LIMITED.
create or replace function public.opening_balances_undo(p_company_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_member uuid;
  v_reason text;
  v_tz text;
  v_fy uuid;
  v_start date;
  v_end date;
  v_e record;
  v_bid uuid;
  v_ids uuid[] := '{}';
  v_rev uuid[] := '{}';
begin
  -- the owner, as fiscal_period_reopen requires it
  v_member := private.authorize(p_company_id, 'accounting.opening');
  if not exists (select 1 from public.company_members m
                  where m.id = v_member and m.company_id = p_company_id and m.role = 'owner') then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'owner')::text;
  end if;

  v_reason := regexp_replace(p_reason, '^[[:space:] ]+|[[:space:] ]+$', '', 'g');
  if v_reason is null or v_reason = '' or char_length(v_reason) > 500 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'reason', 'code', 'invalid')))::text;
  end if;

  perform private.hit('c:' || p_company_id::text || ':opening_balances_undo', 10, 3600);
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

  select c.timezone into v_tz from public.companies c where c.id = p_company_id;
  select f.id, f.start_date, f.end_date into v_fy, v_start, v_end from public.fiscal_years f
   where f.company_id = p_company_id and f.start_date <= (now() at time zone v_tz)::date
     and f.end_date >= (now() at time zone v_tz)::date;

  for v_e in
    select e.id, e.branch_id, e.entry_date from public.journal_entries e
     where v_fy is not null and e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
       and e.entry_date between v_start and v_end
     order by e.posted_at, e.number
  loop
    for v_bid in
      select v_e.branch_id
      union
      select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_e.id
    loop
      perform private.authorize(p_company_id, 'accounting.opening', v_bid);
    end loop;
    v_ids := v_ids || v_e.id;
    -- the engine allows the opening reversal only through this flag; its reason is capped at 400 characters
    v_rev := v_rev || private.reverse_journal(p_company_id, v_e.id, v_e.entry_date, left(v_reason, 400), true);
  end loop;

  if cardinality(v_ids) = 0 then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening', 'code', 'nothing_to_undo')))::text;
  end if;

  update public.opening_import_batches b
     set undone_at = now(), undone_by = auth.uid()
   where b.company_id = p_company_id and b.fiscal_year_id = v_fy and b.undone_at is null;

  perform private.audit_event(p_company_id, 'opening_undo', 'fiscal_years', v_fy, null,
    jsonb_build_object('reason', v_reason, 'entry_ids', to_jsonb(v_ids), 'reversal_ids', to_jsonb(v_rev)));

  return jsonb_build_object('reversed', cardinality(v_ids), 'entry_ids', to_jsonb(v_ids));
end $$;

revoke execute on function public.opening_balances_undo(uuid, text) from public, anon;
grant execute on function public.opening_balances_undo(uuid, text) to authenticated;

-- ================================================================ rate-limit rule
-- Same values as opening_balances_apply; the RPC applies it itself (private.hit, company key).
insert into private.rate_limit_rules (scope, key_type, max_hits, window_seconds)
values ('rpc:opening_balances_undo', 'company', 10, 3600)
on conflict (scope) do nothing;
