# Security settings: two-step verification, security headers, CAPTCHA

T005 Task 13b. What the code does, and the steps only the owner can take in the Supabase, Cloudflare and Vercel dashboards.
No key or secret is written in this repository: only the names of the settings and environment variables.

## 1. Two-step verification (TOTP)

**What the code does**

- Platform admins (rows of `public.platform_admins`): every `admin_*` RPC and `private.is_platform_admin()` (the receipt images)
  refuse a session without the second step (`aal` claim not `aal2`) with `MFA_REQUIRED` (migration `20270120000013_platform_admin_mfa.sql`).
  `/admin` then sends the admin to `/two-step`: the setup (QR code and key) when he has no authenticator, else the code.
- Company members: optional. «التحقق بخطوتين» in the side menu (every member, the cashier too) opens
  `/<company>/settings/two-step`: turn on (setup), turn off (a current code first), status. Once on, every sign-in asks for the code
  before any page (`src/proxy.ts`).
- The database enforces two-step for platform admins only. For a member it is enforced by the app's gate (the proxy), not by the
  RPCs or RLS: someone holding a member's password could still call the Supabase API directly at aal1. Making it binding in the
  database (private.authorize / restrictive RLS for accounts with a verified factor) is a follow-up.

**Point of sale, for a member with two-step on**

- The code is asked at an **online sign-in** only (the proxy runs on page requests).
- A till already signed in on a registered device keeps working **offline** exactly as before: the service worker serves the till,
  sales queue in IndexedDB, the till's lock opens with the member's **POS PIN** (unchanged; it is not the two-step code).
- The till's sync calls (`/api/pos/*`) and Server Actions are never redirected by the gate, so a queued sale uploads as before.
- If the session expires and the member must sign in again, that sign-in (online) asks for the code once; then the till works as before.

**Who is a platform admin in production** (owner decision, 2026-12-17): `the platform admin mailbox`, the one row of `public.platform_admins`
(the same address is the value of `MIZAN_ADMIN_EMAILS`, docs/ops/subscriptions.md). `the production test account` is a production test
merchant account and must **not** be a platform admin. The row is changed by the controller in production, never by code or seed data.

**Production setting (owner, before deploying this task)**

1. Supabase dashboard → the production project → Authentication → **Multi-Factor** (Sign In / Providers → Multi-Factor
   Authentication): **Authenticator app (TOTP)**: enabled (enroll and verify). Leave Phone and WebAuthn off.
2. Deploy. Then, as each platform admin: open `/admin` → set up the authenticator app → type a code. From then on every sign-in asks.

Do step 1 **before** the deploy: with TOTP off, `/two-step` cannot set up an authenticator and every admin page stays closed
(the page says «التحقق بخطوتين غير مفعّل في الخادم»). Members are not affected either way (it is optional for them).
The local/CI stack has the same setting in `supabase/config.toml` (`[auth.mfa.totp] enroll_enabled = true, verify_enabled = true`).

**A platform admin (or a member) lost the phone: recovery by the owner**

There is no backdoor in the app. The owner, signed in to the Supabase dashboard:

1. Confirm who is asking (a call from the known phone number, or in person). Never act on a WhatsApp message alone.
2. Authentication → Users → find the user by e-mail → note the user id.
3. Remove the user's authenticator: in the user's details, the MFA factors section → delete the factor; or SQL Editor:
   `delete from auth.mfa_factors where user_id = '<user id>';` (one row per authenticator; this only removes the second step).
4. Optional, if the phone may be in someone else's hands: in the same user's page, **Sign out** all sessions (or SQL
   `delete from auth.sessions where user_id = '<user id>';`), and ask the user to change the password.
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

**Enforcing it later (owner decision; a one-line change):** when `e2e/csp.spec.ts` is green in CI and a week of production shows no
violation in the browser console of the main pages (login, dashboard, sales, the till, /admin), change the header key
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

1. Supabase → Authentication → Multi-Factor → Authenticator app (TOTP) **enabled**.
2. Apply migration `20270120000013_platform_admin_mfa.sql` with the other T005 files, the staged way (`docs/ops/apply-t004-migrations.md` §2, one file per run with matching `enc_md5`), then merge and deploy. Applied before step 1, it only closes `/admin` until step 1 is done (members are not affected).
3. The platform admin (`the platform admin mailbox`) opens `/admin` and sets up the authenticator app.
4. Turnstile, when wanted: Cloudflare widget → Vercel `NEXT_PUBLIC_TURNSTILE_SITE_KEY` (Production) → redeploy → Supabase CAPTCHA
   with the secret → test.
5. CSP enforcement: later, by the rule of section 2.
