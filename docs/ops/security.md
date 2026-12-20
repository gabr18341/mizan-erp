# Security settings: two-step verification, security headers, CAPTCHA

T005 Task 13b. What the code does, and the steps only the owner can take in the Supabase, Cloudflare and Vercel dashboards.
No key or secret is written in this repository: only the names of the settings and environment variables.

## 1. Two-step verification (TOTP)

**What the code does**

- Platform admins (rows of `public.platform_admins`): every `admin_*` RPC and `private.is_platform_admin()` (the receipt images)
  refuse a session without the second step (`aal` claim not `aal2`) with `MFA_REQUIRED` (migration `20270120000013_platform_admin_mfa.sql`).
  `/admin` then sends the admin to `/two-step`: the setup (QR code and key) when he has no authenticator, else the code.
- Sign-in landing (T005 Task 14, owner 2026-12-17): a platform admin who signs in without an explicit destination lands on `/admin`
  (through `/two-step` first), not on a company; `/admin` lists his own companies as links. The app learns it from the caller's own
  answer to `admin_subscription_requests` (`src/lib/actions/landing.ts`); nothing about any other account is asked.
- Company members: optional. «التحقق بخطوتين» in the side menu (every member, the cashier too) opens
  `/<company>/settings/two-step`: turn on (setup), turn off (a current code first), status. Once on, every sign-in asks for the code
  before any page (`src/proxy.ts`).
- The database enforces it for members too (migration `20270121000008_member_mfa_enforced.sql`, owner 2026-12-20): an account with a
  verified authenticator acts only from an aal2 session. Every RPC answers `MFA_REQUIRED` below it (`private.authorize`, after
  `NOT_A_MEMBER`), and the restrictive policy `mfa_aal2` on every public table and on `storage.objects` reads nothing. So a session made
  with the password alone, or with an emailed recovery link alone, can no longer read or change the company's data through the
  Supabase API. An account without a verified authenticator is unchanged. The app's gate (the proxy) stays, for the redirect to
  `/two-step`. A new public table must create its own `mfa_aal2` policy (pgTAP `member_mfa_01` fails otherwise).
- Password recovery: the emailed link is good for 15 minutes after it is opened (`RECOVERY_MAX_AGE_SECONDS`). After that, or once the
  link was used, `/reset-password` sends a signed-in visitor to `/forgot-password?expired=1`, which says so.

**Point of sale, for a member with two-step on**

- The code is asked at an **online sign-in** only (the proxy runs on page requests).
- A till already signed in on a registered device keeps working **offline** exactly as before: the service worker serves the till,
  sales queue in IndexedDB, the till's lock opens with the member's **POS PIN** (unchanged; it is not the two-step code).
- The till's sync calls (`/api/pos/*`) and Server Actions are never redirected by the gate, so a queued sale uploads as before.
- A till whose session is older than the member's two-step (signed in before it was turned on, so aal1) is answered `MFA_REQUIRED`
  by the server (`20270121000008`): selling stops with «سجّل الدخول من جديد وأنت متصل وأدخل الرمز», the queue is kept and uploads after
  that sign-in.
- If the session expires and the member must sign in again, that sign-in (online) asks for the code once; then the till works as before.

**Who is a platform admin in production** (owner decision, 2026-12-17): the platform admin mailbox («بريد إدارة المنصة», the address the
owner keeps outside this public repository), the one row of `public.platform_admins`; the same address is the value of
`MIZAN_ADMIN_EMAILS` (docs/ops/subscriptions.md). The production test account (a merchant used for testing) must **not** be a platform
admin. The row is changed by the controller in production, never by code or seed data. No address is written here: the repository is public.

**First enrollment is trust-on-first-use.** Whoever completes the setup first owns the second step: while an admin account has no
authenticator and TOTP is enabled, anyone holding its password can set up their own. So the order depends on whether the
`platform_admins` row already exists.

*This release (production today: the platform admin mailbox's row ALREADY exists).* One order, the same in `docs/ops/production-deploy.md`
(steps D0 and E1–E2) and `docs/ops/subscriptions.md` §2:

1. **Immediately before the deploy** (the merge in production-deploy D1, not hours earlier), the owner enables TOTP:
   Supabase dashboard → the production project → Authentication → **Multi-Factor** (Sign In / Providers → Multi-Factor Authentication):
   **Authenticator app (TOTP)**: enabled (enroll and verify). Leave Phone and WebAuthn off.
2. Deploy.
3. **Immediately after the deploy, before anything else**, the admin mailbox account signs in: a platform admin lands on `/admin`, which
   sends him to the setup («التحقق بخطوتين إلزامي قبل فتح لوحة الإدارة») → scan the QR code (or type the key) → type a code → `/admin`
   opens.
4. The owner checks in the Supabase dashboard (Authentication → Users → that user → MFA factors) that **exactly one verified** TOTP factor
   exists. Anything else (none, two, one he did not make): the recovery steps below (remove the factors, end every session, change the
   password), then step 3 again.

Residual risk: for the few minutes between step 1 and step 3 someone holding the admin account's password could enroll first, and that
password is known only to the owner.

*Any admin added LATER (a new row): the stricter order, enroll first, then the row.* The account signs in as an ordinary user and opens
`/two-step` (or «التحقق بخطوتين» in a company's menu, if it is a member) → sets up the authenticator → types a code; the owner checks the one
verified factor (step 4 above); only then the controller adds the `platform_admins` row.

With TOTP off, `/two-step` cannot set up an authenticator and every admin page stays closed (the page says «التحقق بخطوتين غير مفعّل في
الخادم»). Members are not affected either way (it is optional for them). The local/CI stack has the same setting in `supabase/config.toml`
(`[auth.mfa.totp] enroll_enabled = true, verify_enabled = true`).

**Expected in the logs** (T005 Task 14): every visit of a signed-in merchant to `/` asks `admin_subscription_requests` whether the caller
is a platform admin (the landing probe); for a merchant it answers `INSUFFICIENT_PERMISSION`, so one such error per visit to `/` in the
Postgres / PostgREST logs is expected and harmless.

**A platform admin (or a member) lost the phone: recovery by the owner**

There is no backdoor in the app. The owner, signed in to the Supabase dashboard:

1. Confirm who is asking (a call from the known phone number, or in person). Never act on a WhatsApp message alone.
2. Authentication → Users → find the user by e-mail → note the user id.
3. Remove the user's authenticator: in the user's details, the MFA factors section → delete the factor; or SQL Editor:
   `delete from auth.mfa_factors where user_id = '<user id>';` (one row per authenticator; this only removes the second step).
4. **Required:** in the same user's page, **Sign out** all sessions (or SQL `delete from auth.sessions where user_id = '<user id>';`),
   and ask the user to change the password. Deleting the factor does not end the sessions that already exist: the lost phone (or whoever
   holds it, or a stolen session) keeps its signed-in session and its refresh token, and stays at aal2 until the next refresh. Only
   ending every session closes them.
5. Tell the user to sign in: an admin is sent to the setup again at `/admin`; a member turns it on again from «التحقق بخطوتين».

If the **owner himself** is the only platform admin and lost the phone, the same steps apply (the Supabase dashboard is protected by
the owner's own Supabase account, which should have its own two-step on).

## 2. Security headers

Set on every response by `next.config.ts` → `src/lib/security-headers.ts`:

| Header | Value |
| --- | --- |
| Strict-Transport-Security | `max-age=63072000; includeSubDomains` (no `preload`) |
| X-Content-Type-Options | `nosniff` |
| Referrer-Policy | `strict-origin-when-cross-origin` (`same-origin` on /invite and /auth, `no-referrer` on /share) |
| X-Frame-Options + CSP | `DENY` + `frame-ancestors 'none'` (enforced) |
| Permissions-Policy | `camera=(), microphone=(), geolocation=()` (the app uses none of them) |
| Content-Security-Policy-Report-Only | the full policy (below) |

**Why the full CSP is report-only.** The app uses `cacheComponents` (Partial Prerendering). Next's CSP guide
(`node_modules/next/dist/docs/01-app/02-guides/content-security-policy.md`): a nonce needs every page rendered per request, and
"Partial Prerendering (PPR) is incompatible with nonce-based CSP". Without nonces, Next's inline bootstrap scripts need
`'unsafe-inline'` in `script-src`. The report-only policy is the allowlist: the app, the Supabase project (https and wss),
`https://challenges.cloudflare.com` (Turnstile), `blob:` and `data:` images (receipt previews, the two-step QR), the same-origin
service worker; `object-src 'none'`, `base-uri 'self'`, `form-action 'self'`; `https://vercel.live` on preview deployments only.

**Enforcing it later (owner decision; a one-line change).** The report-only policy has no reporting endpoint (none is added: a violation
only appears in the visitor's browser console), so "production shows no violation" cannot be read from a log. The criterion is what can be
observed: (1) `e2e/csp.spec.ts` green on CI, and (2) a manual check in production, browser developer tools open on the Console, of
/login, /signup, /forgot-password, the dashboard, sales/new, /admin, and the **real till `/pos/<terminal>` on an approved device**
(online and after going offline; the e2e covers the till only through /design/pos): no "Content-Security-Policy-Report-Only" message.
Then change the header key
`Content-Security-Policy-Report-Only` to be merged into `Content-Security-Policy` in `securityHeaders()` (and update its test).
It blocks foreign scripts, frames, plugins and `<base>` hijacking; it does not stop an inline script injection
(`'unsafe-inline'`), which only nonces could, at the cost of caching.

## 3. CAPTCHA: Cloudflare Turnstile on sign-in, sign-up, forgot password (and the resend of the confirmation e-mail)

**What the code does.** With `NEXT_PUBLIC_TURNSTILE_SITE_KEY` set, the four forms show the Turnstile widget (its script is loaded
only by these forms, on demand), keep the button disabled until a token exists, and send the token to Supabase Auth
(`captchaToken` on signInWithPassword, signUp, resetPasswordForEmail, resend). Supabase checks it with the **secret** key.
A failed check says «لم نتمكن من التحقق من أنك لست روبوتاً — أعد تحميل الصفحة وحاول مرة أخرى»; a script that cannot load says so
with «حاول مرة أخرى». With the variable unset (local, CI, production today) nothing is rendered and no token is sent.

**Owner steps, in this order** (the order matters: Supabase rejects every sign-in without a token once CAPTCHA is on):

1. Cloudflare dashboard → Turnstile → **Add widget**: name «Mizan app», hostname `app.mizan-erp-sd.com` (add the preview domain only if
   previews must sign in), mode **Managed**. Keep the **site key** and the **secret key** (do not paste the secret anywhere but step 4).
2. Vercel → the project → Settings → Environment Variables: `NEXT_PUBLIC_TURNSTILE_SITE_KEY` = the site key, environment
   **Production**. (Public by design: it is in the page.)
3. **Redeploy production** and check `/login` shows the widget. Sign-in still works: Supabase ignores the token while CAPTCHA is off.
4. Supabase dashboard → Authentication → **Attack Protection** (Bot and Abuse Protection) → Enable CAPTCHA protection → provider
   **Cloudflare Turnstile** → paste the **secret key** → Save.
5. Check: sign in, sign up, forgot password on production. Each must work; a sign-in from a page without the widget must fail.

Never do step 4 before step 3 is live: every sign-in, sign-up and reset would fail with «لم نتمكن من التحقق…».
To turn it off, reverse the order: disable in Supabase first, then remove the variable and redeploy.

## 4. Summary: the owner's production steps, in order

1. Apply migration `20270120000013_platform_admin_mfa.sql` with the other T005 files, the staged way (`docs/ops/apply-t004-migrations.md`
   §2, one file per run with matching `enc_md5`). **From this file until the deploy, `/admin` is closed for everyone:** the RPCs answer
   MFA_REQUIRED and the old app has no `/two-step` page, so it shows «no permission». Keep that window short. Members are not affected.
2. Supabase → Authentication → Multi-Factor → Authenticator app (TOTP) **enabled**, immediately before the merge and deploy (§1).
3. Merge and deploy.
4. Immediately after the deploy, before anything else: the platform admin mailbox account signs in and sets up its authenticator; the owner
   confirms exactly one verified factor on that account (§1). An admin added later: enroll first, then the row (§1).
5. Turnstile, when wanted: Cloudflare widget → Vercel `NEXT_PUBLIC_TURNSTILE_SITE_KEY` (Production) → redeploy → Supabase CAPTCHA
   with the secret → test.
6. CSP enforcement: later, by the rule of section 2.
