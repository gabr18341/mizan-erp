# Applying the T014-5 migration to production (the audit log as operations; purchase figures hidden in it from who may not see cost)

Owner/controller runbook for the one migration of branch `t014/audit-lines`. Modelled on `docs/ops/apply-t014-count.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270128000002_audit_operations.sql` | `234d61606dd1e9e2f8be102ae5e954f1` | `20270127000001`, or `20270128000001` when T014-3 is in | `20270128000002` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **147 before, 148 after** (148 and 149 when T014-3 is in).

What it does: it gives **one existing function a new body with the same signature, security and grants** (`audit_log_list`) and adds **two indexes** to `audit.log`. The body is the latest one with
its additions marked `/*T14-5>*/ … /*<T14-5*/`; `scripts/__tests__/t14-audit-bodies.test.mjs` proves that no hiding rule moved, that what is added to the statement can only narrow it, and that
the file holds nothing else. **No column, policy, permission or new function, and no row is written or changed.**

**Independent of T014-3 (`supplier-overpay`).** Rehearsed alone, and with it in both orders: the two orders give the same database. The apply file wants the ledger's last version to be the one
before it. **If this one is released first**, T014-3 (`20270128000001`) is lower than the ledger's last version and its apply file cannot be built: renumber it above this one at its rebase.
Never insert a ledger row by hand.

## 0. Order, and when

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2, §3, then the Vercel deploy.
3. The two indexes are built inside the transaction and hold back writes to the log, so every write of the application, while they are built: 3 seconds on a log of 1.2 million rows, far less on
   today's (P3 gives its size).
4. **Between the apply and the deploy the app of today goes on working**: without `{"view": "operations"}` the answer is what it was, row for row (compared on 57 filters for an owner). One thing
   differs, on purpose: a member whose cost view was withdrawn no longer gets purchase orders, invoices and returns, nor the payments, allocations and attachments that name them, nor the suppliers' opening
   balances and their entries; and a supplier's voucher is listed without the documents its draft named and without the mark that a yes to a surplus came with it (T014-3). So the log does not
   tell such a member what a supplier is owed. A customer's allocations are as they were.
5. The new app on a database without this migration shows one line per row; nothing breaks.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 147, '20270127000001'  (or 148, '20270128000001')

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one this file was copied from. STOP: applying would undo that change.
select md5(prosrc) as found from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure and md5(prosrc) <> 'e437edd387d39655166e8e0e615f30bf';

-- P3 the log's size (information), and no name collision: 0 in the last column
select count(*), pg_size_pretty(pg_total_relation_size('audit.log')),
       (select count(*) from pg_indexes where schemaname = 'audit' and indexname in ('log_company_user_idx', 'log_company_number_idx')) from audit.log;

-- P4 who is concerned by the purchase rule: the roles with audit.view whose cost view was withdrawn (expected: none)
select c.name, o.role_code from public.company_role_overrides o join public.companies c on c.id = o.company_id where o.permission = 'inventory.cost.view' and not o.granted;
```

**P5 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different: do not apply until the difference is found.

| F1 functions | before | after |
|---|---|---|
| alone | 379 `d2f3bf432b7cf21fe8241563e504f3c2` | 379 `37d3ede5ba432546f6803d2b11e52b3a` |
| T014-3 is in | 379 `6371320bb0c3f54a5a9655334c5ead72` | 379 `4cebea42c916a6869d966d146df60890` |

F2 (1848 `91b902e0779165addc49be66bbd613b6`) and F3 (389 `4e9ddb8a61a1b2c37f60fff4ccce1792`) are the same before and after.

## 2. The apply (self-checking apply file)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270128000002_*.sql' --prev 20270127000001 --out /path/outside/the/repo/t014-audit-apply --label T014-5
```

(`--prev 20270128000001` when T014-3 is in.) Expect exactly 1 line with the md5 of the table above (about 25 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It sets
`lock_timeout = '5s'`: if it fails on a lock, nothing was applied; run it again.

Rehearsed on the local harness with this very file: an altered text is refused, it is applied whole, and a second Run is refused.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 148 (or 149), '20270128000002'

-- A2 the function: the new body, and the same rights
select md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure;   -- bbc8b462fd1d5a9dba0dfce73f4184a6  t  t  f

-- A3 the indexes: 2, valid
select count(*) from pg_index i join pg_class c on c.oid = i.indexrelid where c.relname in ('log_company_user_idx', 'log_company_number_idx') and i.indisvalid;   -- 2
-- A4 = the row «after» of P5
```

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. Settings > «سجل التدقيق»: one line per operation, in words. Post a sale: one line, «اعتماد فاتورة المبيعات INV-…», with its total; its number opens the invoice.
2. Change a customer's debt limit: «تعديل العميل …», with the limit before and after.
3. «نوع العملية» has «فواتير المشتريات»; choose it, and only purchase invoices are listed.
4. Write a part of a document's number: its operations are found.
5. «الأقدم» goes on where the page ended, with no operation twice.

## 5. Known limits and rollback

- **An operation is one call of the app**: «احفظ ورحّل» is two (saved, posted) and gives two lines. The sales a till uploads together are one line that names five more and counts the rest.
- **An operation of more than 4,000 rows** (a very large import) is told by its event; its other documents beyond those rows are not counted.
- **Two operations of one member in the same microsecond** would be one line. Nothing more than he may read is in it.
- **A record the reader cannot open** (another branch's, a deleted draft) keeps its line, with its number and no name, figure or link. The log lists the operations of every branch to whoever may
  read it, as it did.
- **The log alone is closed, not the tables**: a member with `cash.vouchers.post` and no cost view can still select `voucher_allocations` (and a draft voucher's `draft_allocations`) through the
  API, as before this migration. Their policies are not touched here.
- **No sign-in is in the log**: the database records none.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5. Build it again, and take the values of this page again.
