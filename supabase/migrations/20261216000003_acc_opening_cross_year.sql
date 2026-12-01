-- T002 follow-up C: opening import across the fiscal-year start (owner decision 2026-12-01).
-- A new opening is REFUSED while an INCOMPLETE import exists in a PREVIOUS fiscal year, and the OWNER can undo that
-- incomplete import. Signatures, security definer, search_path, grants, authorization order, rate-limit hooks and audit
-- are unchanged; the three bodies are those of 20261216000002 (the latest definitions; nothing later redefines them)
-- with the changes marked "T002C".
--  * "Incomplete previous-year import": opening_import_batches rows of the company, not undone, whose fiscal year ended
--    before today (company time zone), with fewer applied batches (rows) than batch_count. The latest such year wins.
--  * opening_balances_apply (array and batch form): VALIDATION_FAILED {field:'opening', code:'incomplete_previous_year',
--    fiscal_year:<its start date>, applied, batch_count}. The check runs after the per-company lock and AFTER the replay
--    lookup of the batch form, so a lost-answer resend of an already committed batch of that old import still returns
--    its stored result; any new posting -- a new import, the array form, or a later batch of the old import (it cannot be
--    completed in the new year) -- is refused.
--  * opening_balances_validate reports the same error (without writing), except for a replay of an applied batch of
--    that old import; for that import the fiscal-year conflict is replaced by this code.
--  * opening_balances_undo (owner): undoes the incomplete previous-year import first (its entries only, reversed on their
--    own dates; a closed year => PERIOD_CLOSED {date, reason:'year_closed'}, a closed period => the engine's
--    PERIOD_CLOSED; nothing is reopened); otherwise the current year as before. The result and the audit event carry
--    `fiscal_year` (start date of the year undone), so the screen can tell the owner that a second undo is needed when
--    the current year also holds opening entries. Complete imports of earlier years are never touched.
--  * fiscal_year_close (owner decision 2026-12-01): refuses while the year holds an incomplete opening import
--    (VALIDATION_FAILED {field:'opening', code:'incomplete_import', applied, batch_count}), so a year can no longer be
--    closed in the state undo could not reverse. Undo's year_closed refusal stays as a defensive branch.

-- ================================================================ opening_balances_validate
-- Body of 20261216000002 (latest); T002C changes marked.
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
  -- T002C: an incomplete import of an earlier fiscal year
  v_inc_import uuid;
  v_inc_fy uuid;
  v_inc_start date;
  v_inc_end date;
  v_inc_status text;
  v_inc_applied int;
  v_inc_count int;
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

  -- T002C: an import of an earlier fiscal year that stopped before its last batch
  select b.import_id, f.id, f.start_date, f.end_date, f.status, count(*)::int, max(b.batch_count)
    into v_inc_import, v_inc_fy, v_inc_start, v_inc_end, v_inc_status, v_inc_applied, v_inc_count
    from public.opening_import_batches b
    join public.fiscal_years f on f.company_id = b.company_id and f.id = b.fiscal_year_id
   where b.company_id = p_company_id and b.undone_at is null and f.end_date < v_today
   group by b.import_id, f.id, f.start_date, f.end_date, f.status
  having count(*) < max(b.batch_count)
   order by f.start_date desc, b.import_id
   limit 1;

  -- T002B: the state of the import (read only)
  if v_batch then
    select * into v_first from public.opening_import_batches b
     where b.company_id = p_company_id and b.import_id = v_import order by b.batch_no limit 1;
    if found then
      if v_first.undone_at is not null or v_first.created_by is distinct from auth.uid()
         or (v_first.fiscal_year_id is distinct from v_fy
             and v_import is distinct from v_inc_import) then   -- T002C: that import is reported below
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

  -- T002C: refused while an earlier year's import is incomplete, except a replay of one of its applied batches
  if v_inc_import is not null and not (v_batch and v_import = v_inc_import and v_state = 'replay') then
    v_errors := v_errors || jsonb_build_object('field', 'opening', 'code', 'incomplete_previous_year', 'fiscal_year', v_inc_start,
                             'applied', v_inc_applied, 'batch_count', v_inc_count);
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
-- Body of 20261216000002 (latest); T002C change marked.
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
  -- T002C: an incomplete import of an earlier fiscal year
  v_inc_import uuid;
  v_inc_fy uuid;
  v_inc_start date;
  v_inc_end date;
  v_inc_status text;
  v_inc_applied int;
  v_inc_count int;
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

  -- T002C: no new opening (array or batch, and no later batch of the old import) while an import of an earlier fiscal
  -- year is incomplete. Placed AFTER the replay return: a lost-answer resend of an already committed batch of that old
  -- import still gets its stored result; only new postings are refused.
  select b.import_id, f.id, f.start_date, f.end_date, f.status, count(*)::int, max(b.batch_count)
    into v_inc_import, v_inc_fy, v_inc_start, v_inc_end, v_inc_status, v_inc_applied, v_inc_count
    from public.opening_import_batches b
    join public.fiscal_years f on f.company_id = b.company_id and f.id = b.fiscal_year_id
   where b.company_id = p_company_id and b.undone_at is null and f.end_date < (select (now() at time zone c.timezone)::date from public.companies c where c.id = p_company_id)
   group by b.import_id, f.id, f.start_date, f.end_date, f.status
  having count(*) < max(b.batch_count)
   order by f.start_date desc, b.import_id
   limit 1;
  if v_inc_import is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening', 'code', 'incomplete_previous_year', 'fiscal_year', v_inc_start,
                             'applied', v_inc_applied, 'batch_count', v_inc_count)))::text;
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
-- Body of 20261216000002 (latest); T002C changes marked.
-- Owner only. When an import of an earlier fiscal year is incomplete (T002C), undoes THAT import first: its posted
-- entries are reversed on their own dates in that year (a closed year => PERIOD_CLOSED {reason: year_closed}; a closed
-- period => the engine's PERIOD_CLOSED); nothing is reopened. Otherwise reverses every posted opening entry of the current
-- fiscal year (batches and legacy alike). Marks the import state undone and writes one 'opening_undo' event.
-- Returns {reversed, entry_ids, fiscal_year (start date of the year undone)}. Errors: INSUFFICIENT_PERMISSION {permission: owner}, VALIDATION_FAILED reason/invalid,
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
  -- T002C: an incomplete import of an earlier fiscal year
  v_inc_import uuid;
  v_inc_fy uuid;
  v_inc_start date;
  v_inc_end date;
  v_inc_status text;
  v_inc_applied int;
  v_inc_count int;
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
  -- T002C: an incomplete import of an earlier fiscal year comes first
  select b.import_id, f.id, f.start_date, f.end_date, f.status, count(*)::int, max(b.batch_count)
    into v_inc_import, v_inc_fy, v_inc_start, v_inc_end, v_inc_status, v_inc_applied, v_inc_count
    from public.opening_import_batches b
    join public.fiscal_years f on f.company_id = b.company_id and f.id = b.fiscal_year_id
   where b.company_id = p_company_id and b.undone_at is null and f.end_date < (now() at time zone v_tz)::date
   group by b.import_id, f.id, f.start_date, f.end_date, f.status
  having count(*) < max(b.batch_count)
   order by f.start_date desc, b.import_id
   limit 1;
  if v_inc_import is not null then
    if v_inc_status = 'closed' then
      -- a closed year is final: nothing is reopened (the engine would refuse the reversal date the same way)
      raise exception using errcode = 'P0001', message = 'PERIOD_CLOSED',
        detail = jsonb_build_object('date', v_inc_start, 'reason', 'year_closed')::text;
    end if;
    v_fy := v_inc_fy;
    v_start := v_inc_start;
    v_end := v_inc_end;
  else
    select f.id, f.start_date, f.end_date into v_fy, v_start, v_end from public.fiscal_years f
     where f.company_id = p_company_id and f.start_date <= (now() at time zone v_tz)::date
       and f.end_date >= (now() at time zone v_tz)::date;
  end if;

  for v_e in
    select e.id, e.branch_id, e.entry_date from public.journal_entries e
     where v_fy is not null and e.company_id = p_company_id and e.source_type = 'opening' and e.status = 'posted'
       and e.entry_date between v_start and v_end
       -- T002C: for the earlier year, only that import's entries (a complete import of that year is never touched)
       and (v_inc_import is null or e.id in (select b.entry_id from public.opening_import_batches b
                                              where b.company_id = p_company_id and b.import_id = v_inc_import
                                                and b.undone_at is null))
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
   where b.company_id = p_company_id and b.undone_at is null
     and (case when v_inc_import is not null then b.import_id = v_inc_import else b.fiscal_year_id = v_fy end);   -- T002C

  perform private.audit_event(p_company_id, 'opening_undo', 'fiscal_years', v_fy, null,
    jsonb_build_object('reason', v_reason, 'entry_ids', to_jsonb(v_ids), 'reversal_ids', to_jsonb(v_rev),
                       'fiscal_year', v_start, 'previous_year_import', v_inc_import));   -- T002C

  return jsonb_build_object('reversed', cardinality(v_ids), 'entry_ids', to_jsonb(v_ids), 'fiscal_year', v_start);   -- T002C
end $$;

revoke execute on function public.opening_balances_undo(uuid, text) from public, anon;
grant execute on function public.opening_balances_undo(uuid, text) to authenticated;

-- ================================================================ fiscal_year_close
-- Body of 20261215000004 (latest; nothing later redefines it); T002C change marked: an opening import of this year that
-- stopped before its last batch => VALIDATION_FAILED {field:'opening', code:'incomplete_import', applied, batch_count}.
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
  -- T002C
  v_inc_applied int;
  v_inc_count int;
begin
  perform private.authorize(p_company_id, 'accounting.period.close');
  -- T002C: the opening functions' per-company lock, taken BEFORE the year/period row locks: an opening batch being
  -- applied holds it until commit (and then takes the period FOR SHARE), so the check below sees its committed row, and
  -- the order "opening lock, then periods" is the same as apply's (no deadlock).
  perform pg_advisory_xact_lock(hashtextextended('opening:' || p_company_id::text, 0));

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
  -- T002C: a year with an incomplete opening import is not closed (it could then never be undone): finish the import or
  -- have the owner undo it first
  select count(*)::int, max(b.batch_count) into v_inc_applied, v_inc_count
    from public.opening_import_batches b
   where b.company_id = p_company_id and b.fiscal_year_id = p_year_id and b.undone_at is null
   group by b.import_id
  having count(*) < max(b.batch_count)
   order by b.import_id
   limit 1;
  if v_inc_count is not null then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(
        jsonb_build_object('field', 'opening', 'code', 'incomplete_import', 'applied', v_inc_applied,
                           'batch_count', v_inc_count)))::text;
  end if;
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

revoke execute on function public.fiscal_year_close(uuid, uuid) from public, anon;
grant execute on function public.fiscal_year_close(uuid, uuid) to authenticated;
