# Task 4 report: RLS policies and isolation tests

## Status: DONE (with concerns)

## Policies (all `for select to authenticated`, one per table)
| table | using |
|---|---|
| plans, roles, role_permissions | true |
| companies | (select private.is_member(id)) |
| company_members, member_branches | (select private.is_member(company_id)) |
| branches | (select private.can_access_branch(company_id, id)) |
| warehouses, pos_terminals | (select private.can_access_branch(company_id, branch_id)) (transit branch_id NULL => true) |
| company_role_overrides, subscription_events | (select private.has_permission(company_id,'settings.manage')) |
| profiles | user_id = (select auth.uid()) |
| platform_admins | no policy and no select grant |
private.approval_tokens: not public, no grants, no policy.
company_members: table select revoked; column select granted on all columns except pin_hash, pin_failed_count, pin_locked_until.
All 13 public tables: enable + force RLS.

## Finding during GREEN (not in brief)
First full run: isolation 01/04/05/07 died with 42501 "permission denied for table X": `authenticated` had NO table SELECT grant in this project (default privileges do not grant it), so RLS never got to run. Fix: migration now `grant select` to authenticated on every public table except platform_admins (none, deliberate) and company_members (column grants). Test 07 accepts 42501 or 0 rows for platform_admins.

## TDD
RED (honest note): the migration was written before the first bundle run, so a separate RED run was not made. The first run with the migration but without the select grant produced `# Looks like you failed 4 tests of 35` (isolation 01, 04, 05, 07 died with 42501). Invariant 01 was known-failing before this task (no force RLS).
GREEN (full suite, 35 test functions, project uejknzetftaujpseeqew):
`ok 14 - tests.test_invariants_01_rls_forced` ... `ok 22..30 - tests.test_isolation_01..09` ... `1..35`, no failures.

## Changed existing tests
- 000_invariants 08: authenticated exempt for exactly is_member/can_access_branch/has_permission; anon none; check_request still exempt. Removed the "invariant 1 expected to fail" comment.
- 001_platform_core 05: authenticated has USAGE on private; anon has no USAGE on private or audit; authenticated none on audit.

## Isolation tests (supabase/tests/platform/isolation.test.sql)
01 A sees 0 of B's rows in every tenant table + positive controls; 02 anon select => 42501 on all 13 tables; 03 insert/update/delete/truncate as authenticated => 42501 on all 13; 04 cashier of B1 sees B1 terminal, W1 + TRANSIT (not W2), branch B1 only; 05 suspended member sees nothing; 06 pin_hash/pin_failed_count/pin_locked_until/select * => 42501, id+role works, exact column grant list; 07 reference/profiles/platform_admins/cashier vs settings.manage tables; 08 policy/grant shape (one policy per table, select-only, authenticated executes exactly the 3 helpers, anon nothing in private); 09 indexes.

## Index check (TRD 07 §3.1)
Every policy column leads an index already: companies.id (pk), branches (company_id,code unique; id pk), warehouses (company_id,branch_id) idx, pos_terminals (company_id,branch_id) idx, company_members (company_id,user_id unique) + (user_id,company_id,status), member_branches pk (company_id,...) + (member_id,branch_id), company_role_overrides pk (company_id,...), subscription_events (company_id,created_at), profiles pk user_id. No new indexes needed.

## Concerns
1. `select *` / PostgREST default select on company_members now fails 42501; the app must list columns. Columns added later (e.g. invite_token_hash in Task 8) are not readable until explicitly granted (intended, but must be remembered).
2. Test 08 hardcodes 13 public tables; it fails when a table is added (intentional prompt to add policy + test).
3. Direct reads of branches/warehouses/pos_terminals rely on can_access_branch checking branch existence in the company; fine.
4. The helpers executable by authenticated are callable directly via RPC if private were exposed; private is not in exposed schemas (Task 6 decision).

## Hardening round
Changes: invariants 09 (policies select-only/authenticated), 10 (every table except allowlist {platform_admins} has a SELECT policy and authenticated select on table or a column), 11 (no INSERT/UPDATE/DELETE/TRUNCATE on any public table for anon/authenticated, table and column level); comment in 000_invariants that Task 5's invariant is 12. Removed the 13-table count, the select-only policy check and the write-grant check from isolation 08 / core 05. platform_admins test now asserts exactly 42501. Suspended-member test also covers an `invited` member with user_id set. Private-access assertions: anon may execute nothing in private except check_request (anon USAGE not asserted; `-- Task 6:` comments); authenticated exactly the three helpers besides check_request. Migration comments: never `grant select on all tables` (would override company_members column exclusion), helpers rely on owner postgres BYPASSRLS, USAGE on private makes invariant 08 the guard.
Commands: `node --test scripts/__tests__/*.test.mjs` (7 pass, 0 fail); `node scripts/db-test-bundle.mjs` then full bundle via execute_sql on uejknzetftaujpseeqew.
TAP: `1..38`, no `not ok` (invariants 01-11 all ok; isolation 01-09 ok).
