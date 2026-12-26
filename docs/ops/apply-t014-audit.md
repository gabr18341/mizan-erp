# Applying the T014-5 migration to production (the audit log as operations; purchase figures hidden in it from who may not see cost)

Owner/controller runbook for the one migration of branch `t014/audit-lines`. Modelled on `docs/ops/apply-t014-count.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270128000002_audit_operations.sql` | `f9c2cea0bd181356d991303b59362fd7` | `20270128000001` | `20270128000002` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **148 before, 149 after**.

What it does: it gives **one existing function a new body with the same signature, owner, security and grants** (`audit_log_list`; one setting is new on it, `plan_cache_mode = force_custom_plan`, so that a reused session does not slow down from its sixth call on) and adds **three indexes** to `audit.log`. The body is the latest one with
its additions marked `/*T14-5>*/ … /*<T14-5*/`; `scripts/__tests__/t14-audit-bodies.test.mjs` proves that no hiding rule moved, that what is added to the statement can only narrow it, and that
the file holds nothing else. **No column, policy, permission or new function, and no row is written or changed.**

The apply file wants the ledger's last version to be the one before it (T014-3, released). Never insert a ledger row by hand.

## 0. Order, and when

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2, §3, then the Vercel deploy.
3. The three indexes are built inside the transaction and hold back writes to the log, so every write of the application, while they are built: 3.6 seconds in all (117 MB) on a log of 1.2 million
   rows, far less on today's. **P3 gives its size: above 1 million rows, run it outside working hours.**
4. **Between the apply and the deploy the app of today goes on working**: without `{"view": "operations"}` a reader with every right gets what he got, row for row (88 filters on four
   companies: no difference). A reader without a right gets less, on purpose, and never more:
   - an operation that holds a document he may not read (a purchase, a supplier's opening balance; a payroll; an advance; a restricted opening) is not there at all: not its entry, its stock,
     its batches or its picture;
   - without the cost view, a supplier's voucher, its events and its entry keep who, when, from where and the payment's own amount, and nothing else: no allocation or count of them, no rate,
     no difference, no discount, no note, no yes to a surplus;
   - nor is a supplier's line of any entry listed, nor the draft lines of an entry that holds one. A customer's allocations are as they were.
5. The new app on a database without this migration shows one line per row; nothing breaks.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 148, '20270128000001'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one this file was copied from. STOP: applying would undo that change.
select md5(prosrc) as found from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure and md5(prosrc) <> 'e437edd387d39655166e8e0e615f30bf';

-- P3 the log's size (information), and no name collision: 0 in the last column
select count(*), pg_size_pretty(pg_total_relation_size('audit.log')),
       (select count(*) from pg_indexes where schemaname = 'audit' and indexname in ('log_company_user_idx', 'log_company_number_idx', 'log_company_hidden_idx')) from audit.log;

-- P4 who is concerned by the hiding: the roles whose cost, payroll or advances view was changed (information)
select c.name, o.role_code from public.company_role_overrides o join public.companies c on c.id = o.company_id where o.permission in ('inventory.cost.view', 'hr.payroll.view', 'hr.advances.manage', 'audit.view');
```

**P5 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different: do not apply until the difference is found.

| F1 functions | |
|---|---|
| before | 379 `6371320bb0c3f54a5a9655334c5ead72` |
| after | 379 `52ff2d366742b7e6fbc19e4bbc72b3e0` |

F2 (1848 `91b902e0779165addc49be66bbd613b6`) and F3 (389 `4e9ddb8a61a1b2c37f60fff4ccce1792`) are the same before and after.

## 2. The apply (self-checking apply file)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270128000002_*.sql' --prev 20270128000001 --out /path/outside/the/repo/t014-audit-apply --label T014-5
```

Expect exactly 1 line with the md5 of the table above (about 39 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It sets
`lock_timeout = '5s'`: if it fails on a lock, nothing was applied; run it again.

Rehearsed on the local harness with this very file: an altered text is refused, it is applied whole, and a second Run is refused.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 149, '20270128000002'

-- A2 the function: the new body, and the same rights
select md5(prosrc), proconfig, prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where oid = 'public.audit_log_list(uuid,jsonb)'::regprocedure;   -- 32b3adbc55481829a2118cedc9ac5fdb  {search_path="",plan_cache_mode=force_custom_plan}  t  t  f

-- A3 the indexes: 3, valid
select count(*) from pg_index i join pg_class c on c.oid = i.indexrelid where c.relname in ('log_company_user_idx', 'log_company_number_idx', 'log_company_hidden_idx') and i.indisvalid;   -- 3
-- A4 = the row «after» of P5
```

Then, in a Run of its own, `analyze audit.log;`: one of the new indexes is on an expression, and the planner knows nothing of it before. It locks out no reader or writer. It is not part of the migration. The same after a restore or
a major upgrade of the database, which lose the statistics: until then a reader without a right waits long for the log (it is right, only slow).

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. Settings > «سجل التدقيق»: one line per operation, in words. Post a sale: one line, «اعتماد فاتورة المبيعات INV-…», with its total; its number opens the invoice.
2. Change a customer's debt limit: «تعديل العميل …», with the limit before and after.
3. «نوع العملية» has «فواتير المشتريات»; choose it, and only purchase invoices are listed.
4. Write a part of a document's number: its operations are found.
5. «الأقدم» goes on where the page ended, with no operation twice.

## 5. Known limits and rollback

- **An operation is one call of the app**: «احفظ ورحّل» is two (saved, posted) and gives two lines. The sales a till uploads together are one line that names five more and counts the rest.
- **An operation of more than 4,000 rows** (a very large import) is told by its event; its other documents beyond those rows are not counted.
- **Two operations of one member in the same microsecond** would be one line. Nothing more than he may read is in it. Two members in one microsecond are two lines, also between two pages.
- **What a hidden thing leaves behind**: the ids of the rows of one call are consecutive, so a gap between two listed ids says that some rows are not listed (how many, not what). An import of
  employees says how many salaries and identities it wrote (`salaries`, `identities`), never the figures. Both as before.
- **A reader without the payroll or the advances view** no longer gets the entries of payrolls and advances from the log. Journals and the general ledger still show them, as before.
- **A new kind of hidden document** has to be added to the list in the function and to the index with it: `scripts/__tests__/t14-audit-bodies.test.mjs` compares the two.
- **A record the reader cannot open** (another branch's, a deleted draft) keeps its line, with its number and no name, figure or link. The log lists the operations of every branch to whoever may
  read it, as it did.
- **The log alone is closed, not the tables**: a member with `cash.vouchers.post` and no cost view can still select `voucher_allocations` (and a draft voucher's `draft_allocations`) through the
  API, as before this migration. Their policies are not touched here.
- **No sign-in is in the log**: the database records none.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5. Build it again, and take the values of this page again.
