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
| `MIZAN_MAIL_FROM` | The sender, of the invitation e-mails too (T010). Its domain must be verified in Resend (the existing `auth.mizan-erp-sd.com`, or a new one such as `mail.mizan-erp-sd.com`). | `Mizan <billing@auth.mizan-erp-sd.com>` |

Production value of `MIZAN_ADMIN_EMAILS` (owner decision, 2026-12-17): the platform admin mailbox («بريد إدارة المنصة»), the same account
as the platform admin. Never put the production test account (a test merchant) here or in `platform_admins`. The addresses are kept by the
owner, not in this public repository.

Set them for Production (and Preview if previews should mail). Redeploy after setting them. Never commit a value; `.env.example`
lists the names only.

## 2. After the migration is applied (in /admin, signed in as a platform admin)

The production platform admin is the platform admin mailbox account (one row in `public.platform_admins`, set by the controller in production, never by
code or seed data). Since T005 Task 13b it needs two-step verification. Its row already exists in production, so the order is the one of
docs/ops/security.md §1 (trust-on-first-use): TOTP enabled immediately before the deploy, the admin enrolls immediately after it, the owner
confirms exactly one verified factor; only then the steps below. An admin added later enrolls first, then gets the row.

1. **Payment methods** («طرق الدفع»): add Bankak (bank, account holder, account number, instructions). Account numbers are typed here only,
   never in code, migrations or seeds. A method can be stopped later; stopped methods are no longer offered.
2. **Plans and prices** («الباقات والأسعار»): the migration keeps the existing plans and limits and sets the yearly price to 10 × monthly
   where it was empty. Add-on prices (extra branch, extra user) start EMPTY = not offered: set them to sell add-ons.
3. **Platform settings**: the platform WhatsApp number the owner's «أبلغ ميزان عبر واتساب» button opens.

## 3. Daily work

- A new request shows on `/admin` (pending first, with the pending count) and arrives by e-mail with a link to `/admin#requests`.
- Check the transfer (transaction number, amount, receipt image «افتح الصورة»), then «اعتمد وفعّل» (a renew activates or extends the period
  from the current end, or from now when expired; a change keeps the end; both set the plan and add-on limits and issue receipt SUBR-nnnnnn;
  see §6 for the amounts) or «ارفض» with a reason the owner sees. A request with nothing due has no transfer to check.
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

## 6. Proration and the company credit (T005 Task 10c, owner decision 2026-12-17, option 2)

**Model.** Every request is one of two kinds, decided by the server when it is sent and checked again when it is approved:

| Kind | When | Price | Period | Limits |
| --- | --- | --- | --- | --- |
| **renew** (فترة جديدة) | first purchase, trial, expired / read-only, or the SAME plan and add-ons as the current paid period (month or year may change) | the full period price | starts at greatest(now, current end) | at approval |
| **change** (تغيير داخل الفترة) | the company has a current paid period and asks for another plan or other add-ons | the prorated difference (upgrade) or a credit (downgrade) | the end does NOT move; the basis (month or year) is the current one | at approval |

"Change and renew" is two requests: first the change, then a renewal. The current paid period is the latest approved request while the
company is active (or suspended) and its end and plan are still that request's (a manual «فعّل» / «مدّد» replaces them, after which the
next request is a renew). A change is refused while a later period is already paid (an early renewal approved: «renewal_queued») and
across currencies.

**Formula** (`private.subscription_quote` in SQL, `src/features/billing/proration.ts` in TS, tested on the same table):

- D = the whole days of the current period; R = the days left counting today, at most D (a period that has not started yet, for example a
  month paid during the trial, has R = D).
- value of the remainder = round(current frozen period price × R / D, 2); new value = round(new period price × R / D, 2) with the price list
  of the day the request is sent (frozen on it); difference = new − current. Each value is rounded half-up to the cent on its own.
  Consequence (fix round 1, m1): the difference can be ONE cent away from rounding (new price − current price) × R / D directly. Example:
  0.01 → 0.02 over 1 of 2 days gives 0.01 − 0.01 = 0.00 here, while (0.01 × 1/2) = 0.005 would round to 0.01. It is never more than one
  cent, it is the same in SQL and TS, and an upgrade followed by its undo on the same day nets exactly 0 (pgTAP sub_20).
- upgrade: due = difference. downgrade: due 0 and the company earns a credit of −difference (no cash refund). renew: due = the full price.
- credit used = least(the company's credit in the plan currency, due); amount due = due − credit used; any leftover credit stays.
- Nothing due (a downgrade, or the credit covers everything): the owner sends the request WITHOUT a transfer or receipt image.

**Worked example** (a 30-day month of «دكان» at 12, a branch add-on at 5):

| Step | R / D | Current value | New value | Difference | Credit used | Amount due | Credit earned | Balance after |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Day 11: add a branch (17 / month) | 20 / 30 | 8.00 | 11.33 | +3.33 | 0 | **3.33** | 0 | 0 |
| Day 16: back to no add-on (12) | 15 / 30 | 8.50 | 6.00 | −2.50 | 0 | **0** | 2.50 | 2.50 |
| Renewal of the next month (12) | — | — | — | — | 2.50 | **9.50** | 0 | 0 |

**Approval recomputes.** The admin's queue shows the amount due when it was sent, what approving NOW would give (the days left keep
moving, the credit may have changed), the amount the owner says he paid and the company's credit. Approval uses the recomputed figures; the
request keeps both quotes (`quote`, `approved_quote`), and `subscription_events` records the amount paid as `amount` and the recomputed due
and credit in `payment_note`. An overpayment is NOT turned into credit (the amount paid is typed by the owner and unchecked); if the owner
paid more than the recomputed due, settle it outside the app or reject and ask for a new request. A change whose period ended, was replaced
by a manual activation or got a renewal queued is refused at approval (`status/stale`): reject it, the owner sends a new one.

**Credit ledger.** `public.company_credit_movements` (company, request, currency, amount ±, reason `downgrade` | `applied`, who, when).
Only the approval writes it, under the company row lock, at most one movement per reason per request; the balance is the sum and never
negative. The owner sees his balance and movements on «الاشتراك»; /admin shows «أرصدة الشركات» per company. The receipt shows the credit
used and earned.

**Manual «فعّل الاشتراك».** It does not touch the credit: the company KEEPS it and the next approved request uses it. The confirmation says so
whenever the company has a credit, even when nothing else would be lost (fix round 1, m6).

**/admin.** A pending request whose approval would now be refused (`status/stale`: the period ended or changed, a renewal got queued, or a
request sent with nothing to pay now has something due) is flagged on its card; reject it so the owner sends a new one. «أرصدة الشركات»
lists 200 company balances at most and says so when the list is cut.

## 7. Still open

- **Terminals on a downgrade (m4, deferred)**: a request that lowers `max_terminals` below the active terminals is not refused; the
  existing terminals keep working and no new one is approved until the count is under the limit.
- **Suspended companies**: the banner says «الشركة موقوفة — تواصل مع ميزان» with no pay link; approving a request of a suspended company
  extends the period but keeps it suspended (as «مدّد» does).
