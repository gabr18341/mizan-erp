-- T002 follow-up D (owner approved 2026-12-01): idempotent manual journals, branch scope of the opening-import policy,
-- voucher replay before today's-state validation. Redefinitions are the latest bodies with the changes marked "T002D";
-- signatures, security definer, search_path, grants, authorization order and audit are unchanged.
--  * journal_entries.client_request_id + partial unique index (company_id, client_request_id). journal_save_draft takes an
--    optional request_id for a NEW manual entry (ignored with id; invalid => request_id/invalid). A repeat (same company
--    and id): another user's => DUPLICATE {field:request_id}; another date, branch or lines (account, branch, side, amount,
--    currency, party) or a reversed entry => VALIDATION_FAILED request_id/conflict; else {id, status, replayed:true}, no
--    write, no audit. It is looked up after authorization and the payload-shape checks but BEFORE the account checks that
--    depend on today's state (not found / group / inactive), so a retry of a saved / posted entry is not refused by them.
--  * journal_post: a posted manual entry with a request id, posted by the caller => the first post's shape + replayed:true
--    (warnings []), no write / audit / period check. Anything else non-draft stays DOCUMENT_NOT_DRAFT. The engine
--    (private.post_journal) and automatic entries are unchanged and never carry a request id.
--  * opening_import_batches: the select policy also requires a member whose scope covers the whole company (owner or
--    all branches); a branch-limited member reads no row (the opening screen gets its blocked states from validate).
--  * voucher_save_draft: the same "replay before today's state" order; a cancelled voucher is a request_id/conflict.
set local lock_timeout = '5s';

-- ================================================================ journal_entries.client_request_id
alter table public.journal_entries add column client_request_id uuid null;
create unique index journal_entries_client_request_uq on public.journal_entries (company_id, client_request_id)
  where client_request_id is not null;

-- ================================================================ journal_save_draft
-- Body of 20261215000004 (latest; nothing later redefines it); changes marked T002D.
-- T002D: request_id? (uuid string) makes a NEW manual entry's save idempotent per company (ignored together with id).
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
        end if;
      exception when others then
        v_errors := v_errors || jsonb_build_object('field', 'account_id', 'code', 'invalid', 'line', v_i);
      end;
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

-- ================================================================ journal_post
-- Body of 20261215000004 (latest; nothing later redefines it); change marked T002D: a repeat of the post of a manual entry
-- saved with a request id and posted by the caller returns the first post's result (+ replayed), no write / audit / period
-- check; everything else non-draft stays DOCUMENT_NOT_DRAFT.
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
  -- T002D: a repeat of an earlier post (lost answer): same authorization (the entry's branch and its lines'), no write
  if v_e.status = 'posted' and v_e.client_request_id is not null and v_e.posted_by = auth.uid() and v_e.source_type = 'manual' then
    for v_b in
      select v_e.branch_id
      union
      select l.branch_id from public.journal_lines l where l.company_id = p_company_id and l.entry_id = v_e.id
    loop
      perform private.authorize(p_company_id, 'accounting.journal.post', v_b);
    end loop;
    return jsonb_build_object('id', v_e.id, 'number', v_e.number, 'status', v_e.status, 'warnings', '[]'::jsonb, 'replayed', true);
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

-- ================================================================ voucher_save_draft
-- Body of 20261216000001 (latest); changes marked T002D: the request-id replay is looked up before the errors that only
-- reflect today's state (a box / account not found, inactive, a group) are raised, and a cancelled voucher is a conflict.
-- p_voucher: {id?, type, voucher_date? 'YYYY-MM-DD' (default today, company time zone), cash_account_id, amount (box
-- currency), reference?, notes? (note), attachment_path?,
--   expense:  category_account_id
--   transfer: to_cash_account_id (same currency, another box)
--   receipt / payment: party_type + party_id (customer | supplier | employee) [+ allocations] OR counter_account_id}.
-- The voucher belongs to the branch of cash_account_id. Permission: cash.expense.post for an expense, else
-- cash.vouchers.post, at EVERY branch the voucher touches (both boxes of a transfer, and an existing draft's own).
-- T002A: request_id? (uuid string) makes a NEW voucher's save idempotent per company; ignored together with id.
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
        elsif v_type <> 'expense' and (v_acc.system_key is not null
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

revoke execute on function public.journal_save_draft(uuid, jsonb), public.journal_post(uuid, uuid),
  public.voucher_save_draft(uuid, jsonb) from public, anon;
grant execute on function public.journal_save_draft(uuid, jsonb), public.journal_post(uuid, uuid),
  public.voucher_save_draft(uuid, jsonb) to authenticated;

-- ================================================================ opening_import_batches: branch scope
-- A row is visible to members with accounting.opening whose scope covers the whole company (the owner or an all-branches
-- member): its `result` carries company-wide figures (the 3214 balance). Same helpers as the other permission-aware
-- policies (private.has_permission); the scope is read from the caller's own company_members row (column grant includes
-- user_id, role, all_branches, status).
drop policy opening_import_batches_select on public.opening_import_batches;
create policy opening_import_batches_select on public.opening_import_batches
  for select to authenticated using (
    (select private.has_permission(company_id, 'accounting.opening'))
    and exists (select 1 from public.company_members m
                 where m.company_id = opening_import_batches.company_id and m.user_id = (select auth.uid())
                   and m.status = 'active' and (m.all_branches or m.role = 'owner')));
