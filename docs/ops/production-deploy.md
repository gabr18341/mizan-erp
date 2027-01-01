# Production release checklist (T005)

The owner's checklist for releasing `feat/t005` (and the template for later batches). **Every step that touches production is done or
approved by the owner**; no agent applies, pushes, merges or deploys without that approval. Order is fixed: CI green → settings that must
come first → staged apply → merge and deploy → first sign-ins → smoke → watch. The old plan's `supabase db push` is not used
(`docs/tasks/T005-purchases-hr-launch.md` Task 8 is superseded by this file).

Tick each line in the release log with the time and who did it.

## A. Before the apply (no production change)

1. [ ] The branch is reviewed; CI fully green on its last commit (db, db-concurrency, db-upgrade, types-drift, e2e, bundle-size, ci-ok).
2. [ ] **Perf workflow dispatched by hand** on that same commit (GitHub → Actions → `perf` → Run workflow; `.github/workflows/perf.yml`).
       It is manual by design and not in ci-ok. Green, and its summary kept in the release log.
3. [ ] `docs/ops/apply-t005-migrations.md` §1 checks P1–P9 run on production (read-only), every answer as written. P3 (orphan parties)
       is 0; P4 shows 4 share types.
4. [ ] A fresh copy of production (`docs/ops/backup-restore.md` §1) taken today. Before the first paying customer: the restore drill
       (§2) done once.
5. [ ] Quiet hour chosen (lock estimate in the apply runbook, P6).

## B. Settings that must come first (owner, dashboards), in this order

From `docs/ops/security.md` §4 and `docs/ops/subscriptions.md` §1:

1. [ ] (TOTP is NOT turned on here: it is step D0, immediately before the merge; `docs/ops/security.md` §1.)
2. [ ] Vercel → Production environment variables (subscriptions §1): `RESEND_API_KEY` (sending only, Sensitive), `MIZAN_ADMIN_EMAILS`
       (the platform admin mailbox; never the test merchant), `MIZAN_MAIL_FROM` (verified domain). Values are kept outside this repository.
3. [ ] Vercel → Production: `MIZAN_DESIGN_PREVIEW` is **not set** (the app refuses `/design` on production anyway and logs a warning).
       `NEXT_PUBLIC_SIGNUP_OPEN` as the owner decided for launch.

## C. The apply (controller, with the owner's approval)

1. [ ] Stage and apply the 14 files, one execution per file, `enc_md5` matching (`docs/ops/apply-t005-migrations.md` §2).
2. [ ] §3 checks A1–A8 on production.
3. [ ] **Supabase advisors on production after the apply** (security and performance; controller). New findings go to the owner before
       anyone is told the release is live.

## D. Merge and deploy

0. [ ] **Immediately before step 1** (not hours earlier): Supabase → Authentication → Multi-Factor → **Authenticator app (TOTP)
       enabled** (`docs/ops/security.md` §1). Without it no admin can set up two-step and `/admin` stays closed after the deploy.
1. [ ] Merge the PR into `main` (only on green CI and after the last file is applied). The merge deploys production on Vercel.
       Keep the window between file 13 and this deploy short: `/admin` is closed in between.
2. [ ] The deployment is Ready; the previous one is noted for an instant rollback (`docs/ops/rollback.md` §1).

## E. First sign-ins right after the deploy

1. [ ] **The platform admin enrolls two-step at once.** The platform admin mailbox account (its `platform_admins` row already exists in
       production) signs in: since this release a platform admin lands on `/admin` (owner request 2026-12-17), and without an
       authenticator he is taken straight to the setup («التحقق بخطوتين إلزامي قبل فتح لوحة الإدارة»): scan, type a code, `/admin` opens.
       Do it **immediately after the deploy, before anything else** (`docs/ops/security.md` §1). Residual risk: for the minutes between
       D0 and this step someone holding that account's password could enroll first; the password is known only to the owner.
2. [ ] Supabase → Authentication → Users → that user → MFA factors: exactly one **verified** TOTP factor (anything else: the recovery
       steps of security §1, then step 1 again). An admin added **later** follows the stricter order of security §1: enroll first, then
       the controller adds the row.
3. [ ] In `/admin` (subscriptions §2): add the Bankak payment method, set plan prices and add-on prices, set the platform WhatsApp number.
4. [ ] Optional, when wanted: Turnstile in the order of `docs/ops/security.md` §3 (site key → redeploy → secret in Supabase → test).
       CSP enforcement stays report-only until its criterion (security §2) is met.

## F. Smoke test (owner, on production, with the test merchant account, never a real company)

- Sign in as the test merchant: lands on the company dashboard (not `/admin`). Sign in as the platform admin: code, then `/admin`; the
  «نظام شركتك» link opens his company if he is a member of one.
- Purchases: add a supplier, a purchase invoice with one tracked item and a transport cost, post it, pay it; the supplier statement and
  «علينا للموردين» show it; share the purchase order on WhatsApp and open the link in a private window.
- HR: an employee with a salary, one absence, an advance; a payroll draft, approve, pay; the payslip link opens in a private window and
  shows nothing else; the branch manager account cannot see the salary anywhere.
- Subscriptions: the test merchant sends a renewal request with a receipt image; it reaches `/admin` and the admin mailbox; approve it.
- POS: one sale on an approved test device, online; it appears in the sales list.
- `audit.log` for the test company has the expected events and nothing unexpected.

## G. After

1. [ ] Watch Vercel Runtime Logs and Supabase logs for one hour (error lines carry a digest and the company id only). Expected and
       harmless: one `INSUFFICIENT_PERMISSION` from `admin_subscription_requests` in the Postgres / PostgREST logs per merchant visit to
       `/` (the platform-admin landing probe, security §1).
2. [ ] Vercel Firewall rules of TRD 07 §1.6 in place (per-IP limits on `/login`, `/signup`, `/share/*`, `/api/*`, Server Actions).
3. [ ] GitHub protection of `main` per `docs/ops/github-protection.md`, if not done yet.
4. [ ] Before the first paying customer: Supabase **Pro**, PITR on (`docs/ops/backup-restore.md` §3), and the Auth rate limits reviewed
       (`docs/ops/auth-email.md`).
5. [ ] The owner drops the staging schema (`drop schema mizan_stage cascade;`).
6. [ ] Record in the release log: versions, times, advisors' findings, perf summary, smoke result.
