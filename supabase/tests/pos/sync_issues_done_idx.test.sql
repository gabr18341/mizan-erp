-- T004 follow-up round, task 1: the index behind the closed («منتهية») tab of the POS sync-issues review.
-- The query is src/features/pos-review/repository.ts list() for tab = 'done':
--   company_id = $c [and branch_id = $b] and status <> 'open' [and resolved_at < $before] order by resolved_at desc, id desc limit 200
-- under the RLS policy sync_issues_select (can_access_branch and pos.sync.resolve). Helpers: sync.test.sql (tests.pos_new).

-- the plan of a statement as JSON text, run as the given user (RLS applies)
create or replace function tests.sid_plan(p_user uuid, p_sql text)
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform tests.as_user(p_user);
  execute 'explain (format json) ' || p_sql into v;
  perform tests.as_postgres();
  return v;
end $$;

-- every "Index Name" of a plan, sorted, and how many Sort nodes it holds
create or replace function tests.sid_idx(p_plan jsonb)
returns text language sql immutable as $$
  select coalesce(string_agg(n, ' ' order by n collate "C"), '')
    from (select distinct m[1] as n from regexp_matches(p_plan::text, '"Index Name": "([^"]+)"', 'g') as m) x $$;

create or replace function tests.sid_sorts(p_plan jsonb)
returns int language sql immutable as $$
  select count(*)::int from regexp_matches(p_plan::text, '"Node Type": "Sort"', 'g') $$;

create or replace function tests.test_sid_01_done_tab_uses_its_index()
returns setof text language plpgsql as $$
declare
  r jsonb := tests.pos_new('sid01@x.test'); c uuid := tests.tr_k(r, 'company'); u uuid := tests.tr_k(r, 'user');
  b1 uuid := tests.tr_k(r, 'main'); b2 uuid := gen_random_uuid(); b3 uuid := gen_random_uuid();
  t uuid := (r ->> 't1')::uuid; m uuid := (r ->> 'cash_m')::uuid;
  v_before text; p jsonb;
  v_base text;
begin
  perform tests.as_postgres();
  insert into public.branches (id, company_id, code, name_ar) values (b2, c, 'SID2', 'فرع 2'), (b3, c, 'SID3', 'فرع 3');
  -- 20,000 closed issues over 3 branches (resolved / discarded, resolution times spread over days) and 200 open ones
  insert into public.sync_issues (company_id, branch_id, terminal_id, doc_type, client_uuid, kind, status, error_code, payload, device_payload,
                                  uploader_member_id, created_at, resolved_at, resolved_by_member_id, resolution)
  select c, (array[b1, b2, b3])[1 + g % 3], t, 'shift', gen_random_uuid(), 'rejected', case when g % 2 = 0 then 'resolved' else 'discarded' end,
         'SHIFT_UNKNOWN', '{}'::jsonb, '{}'::jsonb, m, now() - interval '100 days' - g * interval '1 second',
         now() - interval '90 days' + g * interval '37 seconds', m, case when g % 2 = 0 then 'retry' else 'discard' end
    from generate_series(1, 20000) g;
  insert into public.sync_issues (company_id, branch_id, terminal_id, doc_type, client_uuid, kind, status, error_code, payload, device_payload, uploader_member_id)
  select c, (array[b1, b2, b3])[1 + g % 3], t, 'shift', gen_random_uuid(), 'rejected', 'open', 'SHIFT_UNKNOWN', '{}'::jsonb, '{}'::jsonb, m
    from generate_series(1, 200) g;
  analyze public.sync_issues;
  v_before := (select (min(resolved_at) + (max(resolved_at) - min(resolved_at)) / 2)::text from public.sync_issues where company_id = c);
  v_base := format('select * from public.sync_issues where company_id = %L and status <> %L', c, 'open');

  -- first page, all branches
  p := tests.sid_plan(u, v_base || ' order by resolved_at desc, id desc limit 200');
  return next is(tests.sid_idx(p), 'sync_issues_done_idx', 'the closed tab, all branches: served by sync_issues_done_idx');
  return next is(tests.sid_sorts(p), 0, '... with no Sort node');
  -- a later page (keyset), all branches
  p := tests.sid_plan(u, v_base || format(' and resolved_at < %L order by resolved_at desc, id desc limit 200', v_before));
  return next is(tests.sid_idx(p), 'sync_issues_done_idx', 'a later page, all branches: served by sync_issues_done_idx');
  return next is(tests.sid_sorts(p), 0, '... with no Sort node');
  -- one branch
  p := tests.sid_plan(u, v_base || format(' and branch_id = %L order by resolved_at desc, id desc limit 200', b2));
  return next is(tests.sid_idx(p), 'sync_issues_done_branch_idx', 'the closed tab, one branch: served by sync_issues_done_branch_idx');
  return next is(tests.sid_sorts(p), 0, '... with no Sort node');
  p := tests.sid_plan(u, v_base || format(' and branch_id = %L and resolved_at < %L order by resolved_at desc, id desc limit 200', b2, v_before));
  return next is(tests.sid_idx(p), 'sync_issues_done_branch_idx', 'a later page, one branch: served by sync_issues_done_branch_idx');
  return next is(tests.sid_sorts(p), 0, '... with no Sort node');
  -- the partial predicate is the query's own: the open issues are not in the indexes
  perform tests.as_postgres();
  return next is((select count(*)::int from pg_indexes where schemaname = 'public' and tablename = 'sync_issues'
                   and indexname in ('sync_issues_done_idx', 'sync_issues_done_branch_idx') and indexdef like '%WHERE (status <> ''open''::text)%'),
                 2, 'both indexes are partial on status <> ''open''');
end $$;
