# Auth email, redirects and CAPTCHA (hosted Supabase)

Owner checklist for the dashboard side of "launch readiness". The code ships in the repo; none of this is applied by CI.
The local stack (`supabase start`) already uses the same templates through `supabase/config.toml`.

## Order of work

1. Domain: buy it and point it at Vercel; note the production origin (`https://<domain>`).
2. Resend: add the sending domain `auth.<domain>`, add the DNS records Resend lists (SPF, DKIM, return-path), wait for "Verified", create an API key restricted to sending.
3. Supabase, Authentication > SMTP Settings: enable custom SMTP with the values below. Send a test message to yourself.
4. Supabase, Authentication > URL Configuration: set Site URL and Redirect URLs (below).
5. Supabase, Authentication > Email Templates: paste the three templates and subjects (below). Send yourself a sign-up and a reset to check them.
6. Vercel project env: confirm `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` point at the same project you just configured.
7. CAPTCHA, last (section "CAPTCHA"): both sides together, or sign-in breaks.
8. Authentication > Sign In / Providers > Email: keep "Confirm email" ON. Do a real sign-up, confirm from the inbox, and land on onboarding.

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
- Redirect URLs (one per line):
  - `https://<domain>/**`
  - `https://*-<vercel-team>.vercel.app/**` (preview deployments; skip on the production project if you do not want previews to sign in)
  - `http://localhost:3000/**` (dev project only)

The app asks for `emailRedirectTo` / `redirectTo` values under `<origin>/auth/confirm`, which must match this list.

## Email templates

Paste each file's contents into the matching template. Files live in `supabase/templates/`.
The links are `{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=<type>&next=<path>` (token-hash flow, verified by the server in `src/app/auth/confirm/route.ts`).

| Dashboard template | File | Subject (paste exactly) | `type` / `next` |
| --- | --- | --- | --- |
| Confirm sign up | `confirmation.html` | `أكّد بريدك الإلكتروني في ميزان · Confirm your email` | `signup` / `/onboarding` |
| Reset password | `recovery.html` | `استعد كلمة المرور في ميزان · Reset your password` | `recovery` / `/reset-password` |
| Change email address | `email_change.html` | `أكّد تغيير بريدك في ميزان · Confirm your new email` | `email_change` / `/` |

Leave "Invite user" and "Magic link" untouched for now (not used: invitations are in-app links, there is no magic-link sign-in).
Do not add images or tracking pixels. If you edit a file, keep the three `{{ ... }}` variables; the local stack picks the change up on `supabase stop && supabase start`.

Known limit: the confirmation link always lands on `/onboarding`. A person who signed up from an invitation link finishes the
confirmation on onboarding and reopens the invitation link from the owner. Fixing it needs the template to carry the original `next`.

## CAPTCHA (Cloudflare Turnstile)

Optional by environment; Supabase and the app must be switched on **together**:

1. Cloudflare dashboard > Turnstile: add a widget for `<domain>` (and the preview domain if wanted). Note the site key and the secret key.
2. Supabase > Authentication > Attack Protection: enable CAPTCHA, provider Turnstile, paste the **secret** key (dashboard only).
3. Vercel > Environment Variables: set `NEXT_PUBLIC_TURNSTILE_SITE_KEY` (the **site** key, public by design) for Production, then redeploy.

Enabling only step 2 makes every sign-up, sign-in, reset and resend fail with a "could not verify" message (no token sent).
Enabling only step 3 shows the widget and sends a token Supabase ignores (harmless). So do step 3 first only if you will do step 2 within minutes.
To turn CAPTCHA off, reverse the order: disable it in Supabase, then unset the env var.

## Rate limits to review (Authentication > Rate Limits)

Auth calls now come from the visitor's browser, so Supabase counts them per end-user IP. Review "Rate limit for sending emails"
(with custom SMTP it is adjustable) and "Rate limit for sign-ups and sign-ins". The app shows "Too many attempts, wait a minute" on a 429.
