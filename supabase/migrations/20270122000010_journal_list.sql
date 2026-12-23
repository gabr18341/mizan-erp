-- Mizan T008-2: the journals list by branch.
--
-- An entry belongs to a branch's list when its header is on that branch or when one of its lines is: the second half cannot be asked of the
-- table through the API at a bearable cost, so the journals page listed every branch whatever the shell said. New: public.journal_list.
--
-- Decisions
--   A. journal_list(p_company_id, p_filters) reads only: {branch_id?, limit? (1..200, 100 when absent), before? {entry_date, created_at, id}}.
--      An unknown key is refused. Without branch_id: every entry whose header is on a branch the member covers, as the table's policy shows him.
--   B. The rows are those the policy journal_entries_select gives the same member (20270120000010), each rule asked once and not once per row:
--      a second factor when he has one; reports.profit.view or accounting.journal.post; the header's branch one he covers; no entry of a
--      payroll or advance voucher he may not read; and without inventory.cost.view no entry that says a cost, except a draft he saved last.
--      A branch he does not cover, or of another company: NOT_FOUND.
--   C. The cost rule of a POSTED entry is written here as one `not exists` over its lines: private.entry_cost_restricted opens a call per
--      entry, seconds on a large company. A posted or reversed entry has no draft_lines (a check of the table), so its lines are all there is.
--      The function is still asked for drafts. supabase/tests/journal_list proves that both say the same.
--   D. `total` = the debits of the entry's lines on the branches he covers, null for a draft: what the page showed.
--   E. Order: entry_date, created_at, id, all newest first; `before` is the key of the last row he has. created_at is given to the microsecond.
--   F. With a branch: the branch's own latest entries are walked first; when they fill the page none older can enter it, and only lines and
--      drafts from that day on are looked at for entries of other branches.
-- No table, policy, index or existing function changes.
set local lock_timeout = '5s';

create function public.journal_list(p_company_id uuid, p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql stable security definer set search_path = '' set statement_timeout = '15s'
as $mzjl$
declare
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
  v_uid uuid := auth.uid();
  v_f jsonb := coalesce(p_filters, '{}'::jsonb);
  v_field text := 'filters';
  v_branch uuid;
  v_limit int := 100;
  v_bd date;
  v_bc timestamptz;
  v_bi uuid;
  v_cost boolean;
  v_all uuid[];
  v_hidden uuid[];
  v_own uuid[];
  v_cut date;
  v_out jsonb;
begin
  -- membership and the second factor; a read (a company whose subscription ended still reads its books)
  perform private.authorize(p_company_id, null, null, false);
  if not (private.has_permission(p_company_id, 'reports.profit.view') or private.has_permission(p_company_id, 'accounting.journal.post')) then
    raise exception using errcode = 'P0001', message = 'INSUFFICIENT_PERMISSION',
      detail = jsonb_build_object('permission', 'accounting.journal.post')::text;
  end if;

  begin
    if jsonb_typeof(v_f) <> 'object' then raise exception 'x'; end if;
    select k into v_field from jsonb_object_keys(v_f) k where k not in ('branch_id', 'limit', 'before') limit 1;
    if found then raise exception 'x'; end if;
    v_field := 'branch_id';
    if coalesce(jsonb_typeof(v_f -> 'branch_id'), 'null') <> 'null' then
      if jsonb_typeof(v_f -> 'branch_id') <> 'string' or (v_f ->> 'branch_id') !~ c_uuid then raise exception 'x'; end if;
      v_branch := (v_f ->> 'branch_id')::uuid;
    end if;
    v_field := 'limit';
    if coalesce(jsonb_typeof(v_f -> 'limit'), 'null') <> 'null' then
      if jsonb_typeof(v_f -> 'limit') <> 'number' or (v_f ->> 'limit')::numeric <> trunc((v_f ->> 'limit')::numeric)
         or (v_f ->> 'limit')::numeric not between 1 and 200 then raise exception 'x'; end if;
      v_limit := (v_f ->> 'limit')::numeric::int;
    end if;
    v_field := 'before';
    if coalesce(jsonb_typeof(v_f -> 'before'), 'null') <> 'null' then
      if jsonb_typeof(v_f -> 'before') <> 'object' or jsonb_typeof(v_f -> 'before' -> 'entry_date') is distinct from 'string'
         or (v_f -> 'before' ->> 'entry_date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
         or jsonb_typeof(v_f -> 'before' -> 'created_at') is distinct from 'string'
         or jsonb_typeof(v_f -> 'before' -> 'id') is distinct from 'string' or (v_f -> 'before' ->> 'id') !~ c_uuid then raise exception 'x'; end if;
      v_bd := (v_f -> 'before' ->> 'entry_date')::date;
      v_bc := (v_f -> 'before' ->> 'created_at')::timestamptz;
      v_bi := (v_f -> 'before' ->> 'id')::uuid;
    end if;
  exception when others then
    raise exception using errcode = 'P0001', message = 'VALIDATION_FAILED',
      detail = jsonb_build_object('errors', jsonb_build_array(jsonb_build_object('field', coalesce(v_field, 'filters'),
        'code', case when v_field in ('filters', 'branch_id', 'limit', 'before') then 'invalid' else 'unknown' end)))::text;
  end;

  select coalesce(array_agg(b.id), '{}') into v_all
    from public.branches b where b.company_id = p_company_id and private.can_access_branch(p_company_id, b.id);
  if v_branch is not null and not v_branch = any (v_all) then
    raise exception using errcode = 'P0001', message = 'NOT_FOUND';
  end if;
  v_cost := private.has_permission(p_company_id, 'inventory.cost.view');
  v_hidden := private.hr_cash_hidden_ids(p_company_id);

  -- the entries whose header is on the branch (or, with none chosen, on any he covers), newest first: one more than the page
  select array_agg(q.id), case when count(*) = v_limit + 1 then min(q.entry_date) end
    into v_own, v_cut
    from (select e.id, e.entry_date
            from public.journal_entries e
           where e.company_id = p_company_id and (v_branch is null or e.branch_id = v_branch) and e.branch_id = any (v_all)
             and (v_bd is null or (e.entry_date <= v_bd and (e.entry_date, e.created_at, e.id) < (v_bd, v_bc, v_bi)))
             and not e.id = any (v_hidden)
             and (v_cost
                  or case when e.status = 'draft'
                          then (e.created_by = v_uid and coalesce(e.updated_by, e.created_by) = v_uid)
                               or not private.entry_cost_restricted(p_company_id, e.id, e.draft_lines)
                          else not exists (select 1 from public.journal_lines l
                                             join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                                            where l.company_id = p_company_id and l.entry_id = e.id and a.is_cost_sensitive) end)
           order by e.entry_date desc, e.created_at desc, e.id desc
           limit v_limit + 1) q;

  with c as (
    select unnest(v_own) as id
    union
    -- entries of other branches with a line on this one
    select l.entry_id from public.journal_lines l
     where v_branch is not null and l.company_id = p_company_id and l.branch_id = v_branch
       and l.entry_date >= coalesce(v_cut, '-infinity'::date) and l.entry_date <= coalesce(v_bd, 'infinity'::date)
    union
    -- a draft has no lines yet: they are in draft_lines, as he typed them
    select e.id from public.journal_entries e
     where v_branch is not null and e.company_id = p_company_id and e.status = 'draft' and e.branch_id <> v_branch
       and e.entry_date >= coalesce(v_cut, '-infinity'::date) and e.entry_date <= coalesce(v_bd, 'infinity'::date)
       and jsonb_typeof(e.draft_lines) = 'array'
       and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(e.draft_lines) = 'array' then e.draft_lines else '[]'::jsonb end) x(l)
                    where replace(replace(replace(lower(x.l ->> 'branch_id'), '-', ''), '{', ''), '}', '') = replace(v_branch::text, '-', ''))),
  r as (
    select e.id, e.number, e.entry_date, e.status, e.source_type, e.description, e.branch_id, e.created_at
      from c join public.journal_entries e on e.company_id = p_company_id and e.id = c.id
     where e.branch_id = any (v_all)
       and (v_bd is null or (e.entry_date, e.created_at, e.id) < (v_bd, v_bc, v_bi))
       and not e.id = any (v_hidden)
       and (v_cost or e.id = any (v_own)
            or case when e.status = 'draft'
                    then (e.created_by = v_uid and coalesce(e.updated_by, e.created_by) = v_uid)
                         or not private.entry_cost_restricted(p_company_id, e.id, e.draft_lines)
                    else not exists (select 1 from public.journal_lines l
                                       join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
                                      where l.company_id = p_company_id and l.entry_id = e.id and a.is_cost_sensitive) end)
     order by e.entry_date desc, e.created_at desc, e.id desc
     limit v_limit + 1),
  n as (select r.*, row_number() over (order by r.entry_date desc, r.created_at desc, r.id desc) as rn from r)
  select jsonb_build_object(
           'rows', coalesce(jsonb_agg(jsonb_build_object(
                     'id', n.id, 'number', n.number, 'entry_date', n.entry_date, 'status', n.status, 'source_type', n.source_type,
                     'description', n.description, 'branch_id', n.branch_id, 'created_at', n.created_at,
                     'total', case when n.status <> 'draft' then
                                (select sum(l.debit) from public.journal_lines l
                                  where l.company_id = p_company_id and l.entry_id = n.id and l.branch_id = any (v_all)) end)
                     order by n.rn) filter (where n.rn <= v_limit), '[]'::jsonb),
           'has_more', count(*) > v_limit)
    into v_out from n;
  return v_out;
end $mzjl$;
revoke execute on function public.journal_list(uuid, jsonb) from public, anon;
grant execute on function public.journal_list(uuid, jsonb) to authenticated;
