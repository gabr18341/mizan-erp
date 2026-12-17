# Protecting `main` on GitHub

Status: the repository has been **public** since 2026-12-05, so GitHub offers branch protection on the Free plan. Whether it is applied
is the owner's to check (`gh api repos/gabr18341/mizan-erp/branches/main/protection`); if not, run the command below once. It needs a
token with admin rights on the repository (`gh auth login` as the owner). The repository being public is also why no production
address, key or account appears in these docs.

## What it enforces

- Every change to `main` goes through a pull request (no direct pushes, also for the owner: `enforce_admins`).
- The pull request can merge only when **`ci-ok`** passes: the one required check (T005 Task 13b, fix round 1). It needs every other job
  and fails when any of them failed or was cancelled. It runs with `if: always()`, so a cancelled run makes it fail instead of leaving it
  "skipped" (GitHub counts a skipped required check as passed). It is bound to GitHub Actions (app id `15368`), so another app cannot
  report it as passed.
- Why one check: with the path filters (`changes`), a job a pull request does not need (docs only, landing only, no database change) is
  **skipped**, and a skipped required check counts as passed; the individual job names are therefore no longer a reliable gate. `changes`
  fails open (any doubt runs everything). `e2e` is the summary of the four `e2e-shard (n)` jobs (also `if: always()`); do not require the
  shards themselves (their names carry the matrix value).
- No force pushes and no deletion of `main`.
- No approval is required, and code-owner review is not enforced: with one maintainer, GitHub never lets the author approve their own
  pull request, so either setting would block every merge. Turn on `require_code_owner_reviews` (with one approval) when a second
  maintainer joins; `.github/CODEOWNERS` already names the owner for CI and the migrations.
- The branch does not have to be up to date with `main` before merging (`strict: false`), to avoid a rebase after every merge.

If `ci-ok` is renamed in `.github/workflows/ci.yml`, update the command in the same pull request, or merges will wait for a check that never reports. A new job must be added to `ci-ok`'s `needs` (scripts/__tests__/ci-workflow.test.ts checks it).

## Command

```bash
gh api -X PUT repos/gabr18341/mizan-erp/branches/main/protection --input - <<'JSON'
{
  "required_status_checks": {
    "strict": false,
    "checks": [
      {"context": "ci-ok", "app_id": 15368}
    ]
  },
  "enforce_admins": true,
  "required_pull_request_reviews": {
    "required_approving_review_count": 0,
    "dismiss_stale_reviews": false,
    "require_code_owner_reviews": false
  },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
```

Check it with `gh api repos/gabr18341/mizan-erp/branches/main/protection`.

## Known flaky check

`e2e` (the "password recovery" test in `e2e/mailbox.spec.ts`) has failed twice and passed on re-run. With protection on, a flaky run
blocks the merge until the job is re-run (Actions → the run → "Re-run failed jobs").
