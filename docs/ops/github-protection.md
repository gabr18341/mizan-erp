# Protecting `main` on GitHub

Status (2026-11-29): **not applied.** The repository is private on the GitHub Free plan, and GitHub allows branch protection
and rulesets on private repositories only from GitHub Pro (personal account) upward. Do not make the repository public to get it.
After upgrading, run the command below once. It needs a token with admin rights on the repository (`gh auth login` as the owner).

## What it enforces

- Every change to `main` goes through a pull request (no direct pushes, also for the owner: `enforce_admins`).
- The pull request can merge only when the eight CI jobs pass: `lint-typecheck`, `unit`, `db`, `types-drift`, `rpc-signatures`,
  `e2e`, `bundle-size`, `landing`. They are bound to GitHub Actions (app id `15368`), so another app cannot report them as passed.
- No force pushes and no deletion of `main`.
- No approval is required, and code-owner review is not enforced: with one maintainer, GitHub never lets the author approve their own
  pull request, so either setting would block every merge. Turn on `require_code_owner_reviews` (with one approval) when a second
  maintainer joins; `.github/CODEOWNERS` already names the owner for CI and the migrations.
- The branch does not have to be up to date with `main` before merging (`strict: false`), to avoid a rebase after every merge.

If a job name in `.github/workflows/ci.yml` changes, update this list in the same pull request, or merges will wait for a check that never reports.

## Command

```bash
gh api -X PUT repos/gabr18341/mizan-erp/branches/main/protection --input - <<'JSON'
{
  "required_status_checks": {
    "strict": false,
    "checks": [
      {"context": "lint-typecheck", "app_id": 15368},
      {"context": "unit", "app_id": 15368},
      {"context": "db", "app_id": 15368},
      {"context": "types-drift", "app_id": 15368},
      {"context": "rpc-signatures", "app_id": 15368},
      {"context": "e2e", "app_id": 15368},
      {"context": "bundle-size", "app_id": 15368},
      {"context": "landing", "app_id": 15368}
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
