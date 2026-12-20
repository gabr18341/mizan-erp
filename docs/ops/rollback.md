# Rollback (T005 Task 14)

Owner runbook: what to do when a release goes wrong. The rule: **the database only moves forward**. There are no down migrations; a bad
migration is answered by a new, reviewed migration (or, in a disaster, a restore), never by hand edits in the SQL editor. The app can be
rolled back in seconds; the database cannot.

## 1. The app (Vercel)

The previous production deployment stays in Vercel. Vercel dashboard → the project → Deployments → the last good production deployment →
**Instant Rollback** (or `Promote to Production`). Use it when the new app misbehaves and the database is fine.

Is the old app safe on the new database? For batch 4 (T005), yes, with one gap:
- The old app calls none of the 55 new RPCs and no changed signature; its till uploads work (`pos_sync` keeps its answer for an old till:
  a held sale has no result and stays in the device queue, migration `20270120000001` decision A).
- **`/admin` is closed** under the old app once `20270120000013` is applied: the admin RPCs answer `MFA_REQUIRED` and the old app has no
  `/two-step`. Subscription requests wait until the new app is back. Merchants are not affected.
- The new screens (purchases, HR, payroll, subscription requests) disappear; their data stays and comes back with the new app.

For batch 6 (T007a, `docs/ops/apply-t007a-migrations.md`), the old app is safe on the new database, with one **condition on the
tills**:
- The new till keeps the printed seller on each local invoice (`printedSeller`) and strips it before upload; the old build does not strip
  it, and the server refuses an unknown invoice key (`private.pos_invoice_apply`: `VALIDATION_FAILED {field:'printedSeller',
  code:'unknown'}`). An invoice saved by the new build and uploaded by the old one becomes a rejected sync issue.
- **Before rolling the app back, every till must have uploaded its queue.** A till that has not: keep it closed until the app is rolled
  forward again, then open it online.
- An invoice already rejected this way cannot be retried (the stored payload still holds the key; an edited payload without it is
  `edit_not_allowed`): discard the issue with a reason naming the device invoice number, enter the same sale in the back office as a sales
  invoice, and check the shift's cash difference.

After a rollback, a fix goes through the normal path (branch, CI, review, merge); then promote the new deployment.

## 2. A migration block failed during the apply

The staging block of each file is one transaction: a failed block leaves **nothing** of that file and production stays at the previous
version (`docs/ops/apply-t005-migrations.md` §2 step 5).

1. Read the message. `lock_timeout` (a long transaction held a lock): wait, check `pg_stat_activity`, run the same block again.
   md5 mismatch: re-stage that file. The file-2 guard (orphan parties): stop, show the owner the P3 list, decide per company.
2. **Do not merge** while production is between two versions of the batch: the new app needs every file. The old app keeps working on
   any prefix of the batch (it uses nothing new), except `/admin` after file 13 (§1).
3. If the batch cannot be finished today, leave production at the last good version and say so in the release log; the next day starts
   again at §1 of the apply runbook (P1 then expects the version reached).

## 3. A migration that applied but is wrong

1. Roll the app back first if users are hurt (§1), when the old app is safe on the new database (above).
2. Write a forward-fix migration (next free number), reviewed and tested like any other (pgTAP, the DB harness, CI), and apply it the
   staged way. It redefines the wrong function from its latest body, or adds the missing check; it never drops a table that holds data.
3. Wrong **data** written by a migration's backfill (for T005: the `hr_settings` and leave-type rows of file 7, the `branch_manager`
   `hr.attendance.manage` grant, the yearly prices of file 11): the forward fix corrects them in the same reviewed way, with an audit event.

## 4. Disaster: data lost or corrupted

Restore to a new project from the last copy (`docs/ops/backup-restore.md`: the weekly dump before Pro, PITR after), point the app at it,
and tell the merchants what was lost (everything after the copy). Sales still queued on tills upload again once the till is online. This is
the owner's decision, taken with the controller, never by an agent.

## 5. Record

Every rollback goes in the release log: what happened, when, which deployment or version, what was done, what the merchants saw.
