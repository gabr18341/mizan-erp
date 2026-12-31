# Backup and restore (T005 Task 14)

Owner runbook. Until the production project is on Supabase **Pro**, the platform has no point-in-time recovery: the daily backups of the
free plan cannot be downloaded or restored to a chosen minute. A manual copy every week, plus one restore drill before launch, is the floor.
No connection string, password or file of real data goes into this repository.

## 1. Weekly manual copy (until Pro)

Every week (and always right before a migration batch, `docs/ops/apply-t005-migrations.md` §0), from a machine of the platform team with
the Supabase CLI, logged in as the owner, linked to the production project (`supabase link`; the database password is typed, never saved
in a file in the repository):

```
supabase db dump --linked --schema public,audit,private,marketing --data-only -f mizan-data-$(date +%Y%m%d).sql
supabase db dump --linked --schema public,audit,private,marketing -f mizan-schema-$(date +%Y%m%d).sql
```

- `--data-only` is the data; the second file is the schema of the same moment (the migrations rebuild it too, but the dump proves what
  production actually had). Both are read-only on production.
- `marketing` (the course sign-ups, `docs/ops/marketing-course.md`) belongs in the list from migration `20270201000001` on; leave it out before that. Restoring its schema
  needs the role `marketing_writer` first (roles are not in a dump): apply the migrations, or create the role.
- `auth` is not in the dump (it is not in `--schema`): users, sessions and authenticators live in Supabase Auth. Until Pro, an account
  lost with the project cannot be restored from these files; the members would sign up again with the same address and be re-invited.
- Storage files (logos, receipt images, subscription receipts) are not in the dump. Download the buckets from the dashboard monthly, or
  accept that a restore loses them (the documents themselves stay; the images are evidence, not ledger data).
- Encrypt the files at once (`7z a -p -mhe=on mizan-<date>.7z mizan-*.sql`), keep the password apart from the files, keep 8 weeks, and
  keep one copy off the machine (the owner's encrypted cloud drive). Delete the plain `.sql` files.
- Write in the release log: date, file sizes, `select max(version) from supabase_migrations.schema_migrations;` at that moment.

## 2. Restore drill (once before launch, then each quarter)

The drill proves the copy can be read back. It is done on a **temporary** project, never on production.

1. Create a new free Supabase project (name `mizan-restore-drill-<date>`, same region). It holds a copy of merchant data: only the
   platform team gets access, and it is deleted at step 6.
2. Apply the schema: either all migrations in order (`supabase db push --linked` **is allowed here only**, on the throwaway project), or the
   schema dump of §1. The ledger must reach the same version as the dump.
3. Load the data: `psql "<drill connection string>" -v ON_ERROR_STOP=1 -c 'set session_replication_role = replica;' -f mizan-data-<date>.sql`
   (replica mode keeps triggers, such as the audit and immutability triggers, from firing on loaded rows; it needs the `postgres` role of
   the drill project).
4. Check (read-only), against the same queries run on production at dump time:
   ```sql
   select count(*) from public.companies;
   select count(*) from public.journal_entries; select count(*) from public.journal_lines;
   select count(*) from public.sales_invoices; select count(*) from public.stock_moves;
   -- the ledger balances: every entry's debits equal its credits
   select count(*) from (select entry_id from public.journal_lines group by entry_id
                         having sum(debit) <> sum(credit)) x;                          -- 0
   ```
   The counts equal production's at dump time and the ledger balances.
5. Write in the release log: date, dump date, time taken, the counts, and anything that failed.
6. Delete the drill project.

A restore of production itself (after a disaster) follows the same steps into a **new** project, then the app's environment variables are
pointed at it (Vercel), the Auth settings of `docs/ops/auth-email.md` and `docs/ops/security.md` are set again, and members sign in again.
That is a decision of the owner; `docs/ops/rollback.md` §3.

## 3. After Pro

- Turn on **Point-in-Time Recovery** (Supabase dashboard → Database → Backups). Restores then go to a chosen minute within the retention.
- Keep the weekly copy of §1 for one more month, then monthly (PITR does not protect against a deleted project).
- Run the drill of §2 once with a PITR restore to a new project, so the owner has done it once before it is needed.
