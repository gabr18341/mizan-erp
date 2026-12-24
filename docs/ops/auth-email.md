# Auth email, redirects and CAPTCHA (hosted Supabase)

Owner checklist for the dashboard side of "launch readiness". The code ships in the repo; none of this is applied by CI.
The local stack (`supabase start`) already uses the same templates through `supabase/config.toml`.

## Order of work

1. Domain: buy it and point it at Vercel; note the production origin (`https://<domain>`).
2. Resend: add the sending domain `auth.<domain>`, add the DNS records Resend lists (SPF, DKIM, return-path), wait for "Verified", create an API key restricted to sending.
3. Supabase, Authentication > SMTP Settings: enable custom SMTP with the values below. Send a test message to yourself.
4. Supabase, Authentication > URL Configuration: set Site URL and Redirect URLs (below).
5. Supabase, Authentication > Sign In / Providers > Email: turn ON "Secure password change" (local stack: `secure_password_change = true`, already set).
   What it does: a session older than about 24 hours must re-authenticate before it may change the password. It does NOT require a recovery session.
   The gate on `/reset-password` is a UX gate, not the security boundary. It opens only for a fresh session (under 15 minutes) whose `amr` claim is
   `otp` or `recovery` (GoTrue reports `otp` for a session made by a recovery link; measured on the local stack) AND that carries the httpOnly cookie
   `mz_recovery`, which `/auth/confirm` sets only after a successful recovery verify and which must equal the session's `session_id`.
   The security comes from two facts: only the owner of the mailbox can obtain a fresh `otp` session, and "Secure password change" forces any older session
   to re-authenticate. A fresh ordinary session could still call the Supabase API directly to change its password; that is a Supabase limit.
   Keep "Require current password" OFF, and Phone, Google, every other provider, manual linking and passkeys OFF (T010: why, in `docs/tasks/T010-owner-steps.md` §2).
6. Supabase, Authentication > Email Templates: paste the three templates and subjects (below). Send yourself a sign-up and a reset to check them.
7. Vercel project env: confirm `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` point at the same project you just configured.
8. CAPTCHA, last (section "CAPTCHA"): both sides together, or sign-in breaks.
9. Authentication > Sign In / Providers > Email: keep "Confirm email" ON. Do a real sign-up, confirm from the inbox, and land on onboarding.

## Current setup (2026-11-29)

Until launch all work targets the production project; the dev project is synced to it after launch.

| | Dev (`uejknzetftaujpseeqew`, "Mizan ERP Project") | Production (`upzyyrgkbipkdegfhjvq`, "Mizan ERP Production") |
| --- | --- | --- |
| SMTP | Resend "Connect to Supabase" integration (key "Supabase Integration") | Manual SMTP, key "Supabase Production" (sending only, `auth.mizan-erp-sd.com`), entered by the owner. The Resend integration serves one project only. |
| Site URL | `https://app.mizan-erp-sd.com` | `https://app.mizan-erp-sd.com` |
| Redirect URLs | the four `*.vercel.app` entries, `https://app.mizan-erp-sd.com/`, `https://app.mizan-erp-sd.com/**` | ONLY `https://app.mizan-erp-sd.com/**` |
| Templates | the three files below, with their subjects | the same |
| Password | | minimum 8, Secure password change ON, Confirm email ON |
| Vercel `mizan-erp` | Preview env `NEXT_PUBLIC_SUPABASE_URL` / `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` point here | Production env, same two variables, point here |

The app reads only these two variables. They are plain project variables, not managed by any integration: the Supabase↔Vercel project
connection was deleted on 2026-11-29 (it synced the dev project's credentials, including the service role key and database URLs, into the
Vercel production env). Deleting the connection removed every variable it had created, despite the dashboard saying they would remain.
Do not re-add the connection: it would push secret keys the app never uses. Functions run in `dub1` (`vercel.json`), next to `eu-west-1`.

## Resend SMTP values

| Field | Value |
| --- | --- |
| Host | `smtp.resend.com` |
| Port | `465` (SSL) |
| Username | `resend` |
| Password | the Resend API key (keep it in the dashboard only; never in the repo or in `.env*`) |
| Sender email | `no-reply@auth.<domain>` |
| Sender name | `ميزان` |

Supabase's built-in mailer is limited to a handful of messages per hour and only to team members: it cannot be used at launch.

## URL Configuration

- Site URL: `https://<domain>` (production project). On the dev project use the dev or preview origin.
  The templates build links from `{{ .SiteURL }}`, so a wrong Site URL means links to the wrong host.
- Redirect URLs (one per line). The allow-list decides which host `{{ .RedirectTo }}` may carry, so it must be tight:
  - Production project: ONLY `https://<domain>/**` (the exact production origin; the `/**` is the path glob). Never a host wildcard such as
    `https://*.vercel.app/**` or `https://*-<team>.vercel.app/**`: anyone could name a project to match it and read links built for other people.
  - Dev project only: explicit entries for the preview hosts you use (`https://<project>-git-<branch>-<team>.vercel.app/**`) and `http://localhost:3000/**`.

The app sends `emailRedirectTo = <origin><landing path>` (for example `https://<domain>/invite`; since T010 an invitation's token is never in it) for sign-up and resend, and
`redirectTo = <origin>/auth/confirm?type=recovery&next=/reset-password` for recovery. Both must match this list; otherwise Supabase falls back to the Site URL, which still works (`/` routes to onboarding).

## Email templates

Paste each file's contents into the matching template. Files live in `supabase/templates/`.
The links are `{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=<type>&next=<path>` (token-hash flow). The host is always `{{ .SiteURL }}`; for sign-up `next` is `{{ .RedirectTo }}`. An invited person gets a code and no link (T010). `/auth/confirm` accepts `next` as a relative path or an absolute URL of its own origin and reduces it to a safe path.

A GET on the link only opens a page with one button (`تأكيد`); the button POSTs to `/auth/confirm`, which verifies the token. This keeps mail scanners and link pre-fetchers from spending the one-time token. Links already sent keep working.

| Dashboard template | File | Subject (paste exactly) | `type` / `next` |
| --- | --- | --- | --- |
| Confirm sign up | `confirmation.html` | the one line of `docs/tasks/T010-owner-steps.md` §1 (two subjects, chosen as the body is) | `signup` / `{{ .RedirectTo }}` |
| Reset password | `recovery.html` | `استعد كلمة المرور في ميزان · Reset your password` | `recovery` / `/reset-password` |
| Change email address | `email_change.html` | `أكّد تغيير بريدك في ميزان · Confirm your new email` | `email_change` / `/` |

Leave "Invite user" untouched for now (not used: invitations are in-app links). "Magic link or OTP" (older dashboards: "Magic Link") is `magic_link.html`, subject `رمزك في ميزان · Your Mizan code` (T010): the code of the
invitation page, with no link in it; there is no magic-link sign-in.
`confirmation.html` holds two messages (T010): the ordinary one with its link, and, when the request came from `/invite` (`{{ .RedirectTo }}` is `<Site URL>/invite`), the code alone. Supabase sends this
template to a new or unconfirmed address that asks for a code, and "Magic link or OTP" to a confirmed account: both are needed. Email OTP length must be 8 and its expiry 3600 seconds (`docs/tasks/T010-owner-steps.md`). Do not add images or tracking pixels. If you edit a file, keep its `{{ ... }}` variables; the local stack picks the change up on `supabase stop && supabase start`.

After pasting, send yourself a sign-up from an invitation link and check the rendered link in the mail: `next=` must hold a full URL without `&` or `#` (the app falls back to onboarding when a path would contain them). Check the same on the local stack's mail UI first.

## CAPTCHA (Cloudflare Turnstile)

The canonical owner steps and their order are in [security.md](security.md) §3 (T005 Task 13b); this summary follows the same order.

Optional by environment. The order matters: once CAPTCHA is on in Supabase, every auth call without a token is refused.

1. Cloudflare dashboard > Turnstile: add a widget for `<domain>` (and the preview domain if wanted). Note the site key and the secret key.
2. Vercel > Environment Variables: set `NEXT_PUBLIC_TURNSTILE_SITE_KEY` (the **site** key, public by design) for Production, then
   **redeploy** and check that `/login` shows the widget. Sign-in keeps working: Supabase ignores the token while CAPTCHA is off.
3. Only then: Supabase > Authentication > Attack Protection: enable CAPTCHA, provider Turnstile, paste the **secret** key (dashboard only).

Never do step 3 before step 2 is live: every sign-up, sign-in, reset and resend would fail with "could not verify" (no token is sent).
To turn CAPTCHA off, reverse the order: disable it in Supabase, then unset the env var.

## Rate limits to review (Authentication > Rate Limits)

Auth calls now come from the visitor's browser, so Supabase counts them per end-user IP. Review "Rate limit for sending emails"
(with custom SMTP it is adjustable), "Rate limit for sign-ups and sign-ins" and "Rate limit for token verifications".
The last one matters: the confirm button verifies the token on the server, so every verification counts against Vercel's shared egress IPs, not the visitor's. Raise it above the expected number of confirmations per 5 minutes (default 30 per IP). The app shows "Too many attempts, wait a minute" on a 429.

## Known behaviour of Supabase (cannot be fixed in the app)

- `/recover` answers at once for an unknown address, but for an existing account it returns 429 `over_email_send_rate_limit` on a second request within about a minute.
  The app treats that code as the same neutral success, so its page reveals nothing. Someone calling the Supabase API directly can still tell the difference.
- The per-IP limit `over_request_rate_limit` does not depend on the account and is shown as "Too many attempts".
