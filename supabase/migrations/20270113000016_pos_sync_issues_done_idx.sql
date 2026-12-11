-- T004 follow-up round, task 1: the index behind the closed («منتهية») tab of the POS sync-issues review.
--
-- The query it serves (src/features/pos-review/repository.ts, list(), tab = 'done'):
--   company_id = $c [and branch_id = $b] and status <> 'open' [and resolved_at < $before] order by resolved_at desc, id desc limit ISSUE_LIST_CAP
-- It runs under the RLS policy sync_issues_select (can_access_branch and pos.sync.resolve), which is unchanged.
--
-- Decisions:
--  * The existing sync_issues_terminal_idx (company_id, terminal_id, resolved_at) cannot serve it: terminal_id sits between the company and
--    the sort key, so every page sorts the whole closed history of the company.
--  * Two indexes, because the query has two shapes: branch filter absent (company_id, resolved_at desc, id desc) and present
--    (company_id, branch_id, resolved_at desc, id desc). A single index with branch_id first would not give an ordered scan without the filter.
--  * Both are partial with the predicate `status <> 'open'`, written exactly as the query writes it. The planner cannot derive
--    `resolved_at is not null` from the check ((status = 'open') = (resolved_at is null)), so no other predicate would be matched. The open
--    issues (the small, hot set) stay out of the indexes, and the keyset page (resolved_at < $before) is an index range.
--  * The ordering (resolved_at desc, id desc) is the query's, so the scan needs no Sort node and the limit stops it early.
--  * No RPC, policy, table or column change; no function is redefined.
-- Changes: the two create index statements below.

create index sync_issues_done_idx on public.sync_issues (company_id, resolved_at desc, id desc) where status <> 'open';
create index sync_issues_done_branch_idx on public.sync_issues (company_id, branch_id, resolved_at desc, id desc) where status <> 'open';
