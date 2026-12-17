# Subscriptions and payment requests (T005 Task 10b)

Owner checklist for what the code cannot do by itself. Migration `20270120000011_platform_subscriptions.sql`; the app code is in
`src/features/billing/`. None of this is applied by CI.

## 1. Vercel environment variables (server only, never `NEXT_PUBLIC_`)

The new-request e-mail to the platform team is sent by the app (a Server Action, after the request is stored) through the Resend HTTP API.
If any of the three is missing the request still works and the e-mail is skipped (the server log says `subscription email skipped`).

| Name | What it holds | Example of the form (not a value to copy) |
| --- | --- | --- |
| `RESEND_API_KEY` | A Resend API key with **sending access** only. Create a new one in Resend for this (do not reuse the Supabase SMTP key). Mark it Sensitive in Vercel. | `re_...` |
| `MIZAN_ADMIN_EMAILS` | The platform team's address(es) that receive each new request, separated by commas. | `owner@example.com, billing@example.com` |
| `MIZAN_MAIL_FROM` | The sender. Its domain must be verified in Resend (the existing `auth.mizan-erp-sd.com`, or a new one such as `mail.mizan-erp-sd.com`). | `Mizan <billing@auth.mizan-erp-sd.com>` |

Set them for Production (and Preview if previews should mail). Redeploy after setting them. Never commit a value; `.env.example`
lists the names only.

## 2. After the migration is applied (in /admin, signed in as a platform admin)

1. **Payment methods** («طرق الدفع»): add Bankak (bank, account holder, account number, instructions). Account numbers are typed here only,
   never in code, migrations or seeds. A method can be stopped later; stopped methods are no longer offered.
2. **Plans and prices** («الباقات والأسعار»): the migration keeps the existing plans and limits and sets the yearly price to 10 × monthly
   where it was empty. Add-on prices (extra branch, extra user) start EMPTY = not offered: set them to sell add-ons.
3. **Platform settings**: the platform WhatsApp number the owner's «أبلغ ميزان عبر واتساب» button opens.

## 3. Daily work

- A new request shows on `/admin` (pending first, with the pending count) and arrives by e-mail with a link to `/admin#requests`.
- Check the transfer (transaction number, amount, receipt image «افتح الصورة»), then «اعتمد وفعّل» (activates or extends the period from the
  current end, or from now when expired, sets the plan and add-on limits, issues receipt SUBR-nnnnnn) or «ارفض» with a reason the owner sees.
- Every request, approval, rejection and price / method / settings change is in the audit log (`audit.log`).

## 4. Storage

Bucket `subscription-receipts` (private, 5 MB, JPEG / PNG / WebP / PDF). Images are readable by the company's settings managers (the owner)
and platform admins only, through 60-second signed links.
