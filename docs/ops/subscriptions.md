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

## 5. Manual «فعّل الاشتراك» in /admin (fix round 1, I1)

The older company actions in /admin («فعّل الاشتراك», `admin_subscription_activate`) reset the company's limits to the chosen plan's base and
start the period TODAY (end = today + months). A company that paid for add-ons or still has paid time loses them. The screen therefore asks
for a blocking confirmation naming what would be lost (extra branches, users, terminals, paid days) and points to the requests queue.
Renew a paying company by approving its request; use «مدّد» (extend: keeps the plan and limits, adds months after the current end) for a
goodwill extension.
Follow-up (not done, owner to decide): redefine `admin_subscription_activate` to keep the add-ons and extend from the current end.

## 6. Pending owner decisions

- **Proration (m5)**: there is none today. A request for another plan or more add-ons takes effect at approval: the new limits apply at
  once, and the paid period starts at the CURRENT end (the remaining days of the old plan are not credited or charged). Decide whether an
  upgrade mid-period should be prorated.
- **Terminals on a downgrade (m4, deferred)**: a request that lowers `max_terminals` below the active terminals is not refused; the
  existing terminals keep working and no new one is approved until the count is under the limit.
- **Suspended companies**: the banner says «الشركة موقوفة — تواصل مع ميزان» with no pay link; approving a request of a suspended company
  extends the period but keeps it suspended (as «مدّد» does).
