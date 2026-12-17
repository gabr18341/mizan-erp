# Support paths (T005 Task 14)

What the platform team does when a merchant asks for something the app does not let him do himself. Every path here is done by a person
(the platform admin in `/admin`, or the owner in the Supabase dashboard), never by code with the service role, and every write leaves an
audit record. No address, phone number, key or company data is written in this public repository: the platform team keeps them outside it.

**Identity first, always.** Support never acts on an incoming message alone. The platform team **calls or writes first** to the phone
number the company registered (the owner's profile phone, or the number on the company's subscription requests), and asks two facts only
the owner knows (for example: the name of a branch, the number of the last sales invoice, the plan and the last payment). Write in the
ticket who asked, when, from which number, what was checked and the answer. If anything does not match, stop.

## 1. The sole owner forgot his approval PIN or his POS PIN

The app lets a member with `members.manage` clear another member's PINs, but never his own (`member_clear_pin` / `member_clear_pos_pin`
answer `member_id/self`). A company whose **only** owner forgot his PIN therefore needs support.

1. Check identity (above), on WhatsApp to the registered number.
2. `/admin` (platform admin, two-step done) → the company row → «مسح رموز عضو».
3. «البريد الإلكتروني أو رقم الهاتف»: the member's **full** e-mail or **full** phone (no partial search: `admin_member_find` matches one
   exact value and returns at most 5 members). Every search is written to the company's audit log (`support_member_lookup`).
4. Pick the member, write the reason (it is kept in the company's audit log), «امسح الرموز» (`admin_member_clear_pins`: clears the approval
   PIN, the POS PIN and both lock counters; audit `support_pin_clear` with the reason). It works on a read-only company.
5. Tell the owner to set new PINs from his own settings (a first set needs only his session). Support never sets or reads a PIN.

## 2. The owner lost access to his e-mail

The password reset link goes to the account's e-mail, so an owner without his mailbox cannot use «نسيت كلمة المرور». Memberships are bound
to the account (user id), not to the address, so changing the address keeps the company, the role and the history.

1. Check identity (above). This changes who can sign in to the company: ask the two facts **and** confirm by a call to the registered
   number. If the company has another owner, he confirms too.
2. Supabase dashboard → production project → Authentication → Users → find the user (the old address) → note the user id.
3. Change the user's e-mail to the new address the owner gives (dashboard user details). Do not type the new address anywhere else.
4. In the same user's page: **Sign out** all sessions (or SQL `delete from auth.sessions where user_id = '<user id>';`). If the account had
   two-step on and the owner also lost the phone, remove the factor as in `docs/ops/security.md` §1 (lost phone).
5. Tell the owner to open «نسيت كلمة المرور» with the new address and choose a new password. Note in the ticket the old and new domain
   only (not the full addresses).

A platform admin account is recovered the same way, by the owner of the platform, with two-step set up again **before** it is an admin
again (`docs/ops/security.md` §1, trust on first use).

## 3. A copy of a company's data (on leaving, or to keep a copy)

On the owner's written request only (the ticket). Read-only, the company's own rows only, delivered in an encrypted file.

1. Check identity (above). Only an owner of the company may ask.
2. From a machine of the platform team, connect with the production connection string (Supabase dashboard → Connect; never stored in the
   repository) and read in a **read-only transaction**:
   ```sql
   begin transaction read only;
   -- the tables that hold company rows (run, then use the list for the \copy lines below)
   select table_schema, table_name from information_schema.columns
    where column_name = 'company_id' and table_schema in ('public', 'audit')
      and table_name in (select table_name from information_schema.tables where table_type = 'BASE TABLE')
    order by 1, 2;
   ```
   For each table: `\copy (select * from public.<table> where company_id = '<company id>') to '<table>.csv' with csv header`, and the
   company row itself: `\copy (select * from public.companies where id = '<company id>') to 'companies.csv' with csv header`. Then
   `rollback;`. Leave out columns that hold secrets of the platform (PIN hashes in `company_members`: select the columns explicitly for that
   table, without `pin_hash` and `pos_pin_hash`). Files in storage (logos, receipt images) are downloaded from the dashboard under the
   company's folder only if the owner asks for them.
3. Put the files in one archive encrypted with a long random password (for example `7z a -p -mhe=on company-<date>.7z *.csv`), send the
   archive by e-mail to the owner's account address, and the password by WhatsApp to the registered number (two channels). Delete the
   working copies from the machine afterwards.
4. Record it in the company's audit log (one write, outside the read-only transaction):
   `select private.audit_event('<company id>', 'data_export', 'companies', '<company id>', null, jsonb_build_object('by', 'support',
   'ticket', '<ticket>', 'tables', <n>));`

The export is not a backup of the platform (that is `docs/ops/backup-restore.md`) and does not delete anything. Closing a company is a
separate decision of the owner of the platform.

## 4. A read-only company with sales still on a device

What the merchant sees: the subscription ended; for 3 days the company can still write; after that it is read-only («للقراءة فقط»). The
till keeps selling offline up to 3 days after the end, so a device may hold sales that were not uploaded yet.

What the server does (migration `20270120000001`, decision A): on upload, every sale is judged by its own device time. A sale made inside
the write window is posted even after the company became read-only (up to 30 days after the window closed). A sale dated after the window
is **held** on the device (not refused, no sync issue): it stays in the device's queue and uploads when the subscription is renewed.
A suspended company (a platform decision) uploads nothing.

What support tells the merchant:
1. **Do not clear the browser data or reinstall on that device**: the held sales live only there.
2. Renew from «الاشتراك» (subscription request) and send the transfer; once the platform admin approves it in `/admin`, open the till
   online once: the held sales upload by themselves.
3. If the window closed more than 30 days ago, those sales are refused: the owner enters them by hand as sales invoices after renewal.

What support checks: the audit log of the company has a `pos_sync_after_expiry` event per upload, with the posted and held counts.

## 5. Clearing a control or cost-sensitive flag on an account (O13)

`docs/ops/support-control-cost-flags.md`. Support action only, on a written request from the owner, after the checks there.

## 6. A platform admin (or a member) lost the phone with the authenticator

`docs/ops/security.md` §1 («A platform admin (or a member) lost the phone»).
