# Applying the T013-1 migrations to production (a warehouse for each purchase line, a numbered receipt paper, a supplier return for each warehouse)

Owner/controller runbook for the two migrations of branch `t013/pr1-line-warehouse`. Modelled on `docs/ops/apply-t014-audit.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270130000001_receipt_tables.sql` | `1d351c89473beba67b0da55d42fd0b23` | `20270129000001` | `20270130000001` |
| `20270130000002_purchase_line_warehouse.sql` | `1753593e7adc60ad8a3982d000b8be97` | `20270130000001` | `20270130000002` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **150 before, 151 after the first file, 152 after both**.

What they do:

- File 1: the column `purchase_invoice_lines.warehouse_id` (null on every existing line = the invoice's), the tables `receipt_notes` and `receipt_note_lines` (RLS forced, read-only for the API), the
  permission `inventory.receipt.post` for the owner, the branch manager and the storekeeper, one trigger function, and new bodies for `role_override_set` and `audit_log_list` with its index
  `audit.log_company_hidden_idx` built again. Safe alone: nothing writes the new tables yet.
- File 2: one private function (`receipt_note_issue`) and new bodies for six functions. **Same signatures, owner, security, settings and grants.**
- **No existing row is changed**, and no paper is made for an invoice posted before. An immediate purchase posts what it posted: `scripts/db-purchase-compare.sql` (300 generated purchases, in CI).

| function | md5(prosrc) before | after |
|---|---|---|
| `public.audit_log_list(uuid,jsonb)` | `32b3adbc55481829a2118cedc9ac5fdb` | `753d7a895e55a00802e638b50bcd51ee` |
| `public.purchase_invoice_cancel(uuid,uuid,text)` | `25fee05fd3c8f6099233bce8cf8d8eb9` | `181e88e9dc8a0890bbb64bdd023dfff4` |
| `public.purchase_invoice_post(uuid,uuid,uuid)` | `e4c1c776f121dad6b37e47931b5de056` | `f7e29f76d5bd55bec90850b507b2a5bd` |
| `public.purchase_invoice_save_draft(uuid,jsonb)` | `b3d3743b18a65ec962c5af9d77a97e06` | `c355d4b6338cde1c3921b2bb15bc235e` |
| `public.purchase_return_post(uuid,jsonb,uuid)` | `0afb37754385e4b820c0258089add217` | `6fa979601799449651a16fe2e7998c18` |
| `public.report_stock_slips(uuid,jsonb)` | `cfcfa8339e26c55af5e45d06e9a44991` | `b315e6698c52f6bc249214cbd8aaae1d` |
| `public.role_override_set(uuid,text,text,boolean)` | `bc1a1ec475205691233da3a87bb3e60c` | `08dc024e0ce5109952a29a81ae7993f0` |
| `public.warehouse_upsert(uuid,jsonb)` | `3280df880abed2e882470005d821f26b` | `799be249b27f07d7f1e2ee2d291afc95` |

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (file 1, then file 2), §3, then the Vercel deploy.
3. **Outside working hours.** File 1 alters `purchase_invoice_lines` and builds one index on it and one on `audit.log`, inside its transaction: purchases, and every write that is logged, wait meanwhile.
   Half a second for the whole file on a log of 182,000 rows; P3 gives today's size.
4. **The app of today on the new database goes on working**: its purchases post as before and get their paper, which it does not show. Its save sends no warehouse for a line; only if someone has already
   saved a draft with a line in another warehouse (from the new app) is that draft refused there, with «تغيّرت المسودة — حدّث الصفحة وراجعها», and nothing is lost; a return there of
   goods from two warehouses at once gets the same sentence.
5. **The new app on a database without these files: every purchase save is refused** (the key `warehouse_id` of a line is unknown: «هذه الميزة لم تكتمل بعد على الخادم. حاول بعد قليل.») **and a purchase invoice
   cannot be opened** (the column is missing). So never deploy first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 150, '20270129000001'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('public.audit_log_list(uuid,jsonb)', '32b3adbc55481829a2118cedc9ac5fdb'),
  ('public.purchase_invoice_cancel(uuid,uuid,text)', '25fee05fd3c8f6099233bce8cf8d8eb9'),
  ('public.purchase_invoice_post(uuid,uuid,uuid)', 'e4c1c776f121dad6b37e47931b5de056'),
  ('public.purchase_invoice_save_draft(uuid,jsonb)', 'b3d3743b18a65ec962c5af9d77a97e06'),
  ('public.purchase_return_post(uuid,jsonb,uuid)', '0afb37754385e4b820c0258089add217'),
  ('public.report_stock_slips(uuid,jsonb)', 'cfcfa8339e26c55af5e45d06e9a44991'),
  ('public.role_override_set(uuid,text,text,boolean)', 'bc1a1ec475205691233da3a87bb3e60c'),
  ('public.warehouse_upsert(uuid,jsonb)', '3280df880abed2e882470005d821f26b')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 the sizes (information): what the indexes are built on
select (select count(*) from audit.log) as log_rows, pg_size_pretty(pg_total_relation_size('audit.log')) as log_size, (select count(*) from public.purchase_invoice_lines) as purchase_lines;

-- P4 no name collision: null, null, null, null
select to_regclass('public.receipt_notes'), to_regclass('public.receipt_note_lines'), to_regprocedure('private.receipt_note_issue(uuid,uuid,date)'), to_regprocedure('private.purchase_document_guard()');
```

**P5 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 379 `a3ab74b768a5723483c982cc7d3675e0` | 1848 `91b902e0779165addc49be66bbd613b6` | 389 `4e9ddb8a61a1b2c37f60fff4ccce1792` |
| after file 1 | 380 `270152835fe9eac2f921cc0cde8beeb7` | 1887 `f701c72f137f7acde66865e5e1754feb` | 397 `da358fd5e684c5593fd70550c3bba999` |
| after both | 381 `67aad49298d99f202f196c110fa7a6f4` | the same | the same |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270130*' --prev 20270129000001 --out /path/outside/the/repo/t013-1-apply --label T013-1
```

Expect exactly 2 lines with the md5 of the first table (about 50 KB and 195 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`. They set
`lock_timeout = '5s'`: if one fails on a lock, nothing of it was applied; run it again.

Rehearsed on the local harness with these very files: file 2 first is refused, an altered text is refused, both are applied, a second Run of each is refused, and the schema dump equals that of a
database migrated normally.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 152, '20270130000002'

-- A2 the eight bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('public.audit_log_list(uuid,jsonb)', '753d7a895e55a00802e638b50bcd51ee'),
  ('public.purchase_invoice_cancel(uuid,uuid,text)', '181e88e9dc8a0890bbb64bdd023dfff4'),
  ('public.purchase_invoice_post(uuid,uuid,uuid)', 'f7e29f76d5bd55bec90850b507b2a5bd'),
  ('public.purchase_invoice_save_draft(uuid,jsonb)', 'c355d4b6338cde1c3921b2bb15bc235e'),
  ('public.purchase_return_post(uuid,jsonb,uuid)', '6fa979601799449651a16fe2e7998c18'),
  ('public.report_stock_slips(uuid,jsonb)', 'b315e6698c52f6bc249214cbd8aaae1d'),
  ('public.role_override_set(uuid,text,text,boolean)', '08dc024e0ce5109952a29a81ae7993f0'),
  ('public.warehouse_upsert(uuid,jsonb)', '799be249b27f07d7f1e2ee2d291afc95')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 the new tables: RLS on and forced, empty, and no write for the API: 2 rows, t t f f
select c.relname, c.relrowsecurity, c.relforcerowsecurity, has_table_privilege('authenticated', c.oid, 'INSERT') as ins, has_table_privilege('anon', c.oid, 'SELECT') as anon
  from pg_class c where c.oid in ('public.receipt_notes'::regclass, 'public.receipt_note_lines'::regclass);

-- A4 the log's index: 1, valid
select count(*) from pg_index i join pg_class c on c.oid = i.indexrelid where c.relname = 'log_company_hidden_idx' and i.indisvalid;   -- 1

-- A5 the permission: branch_manager, owner, storekeeper
select role_code from public.role_permissions where permission = 'inventory.receipt.post' order by 1;
-- A6 = the row «after both» of P5
```

Then, in a Run of its own, `analyze audit.log;`: the index built again is on an expression, and the planner knows nothing of it before. It locks out no reader or writer.

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. «اشتريت بضاعة» with one item: posted as before; its page lists its stock slip with a `GRN-` number, which opens the paper and prints it.
2. A branch with two warehouses, a full invoice of two items, one into each: two papers, «اطبع كل الأذون» prints both, and each warehouse's stock is right.
3. «أرجع بضاعة» on it asks «من أي مخزن ترجع؟»; return one piece from the second: only that warehouse's stock falls.
4. Another such invoice, cancelled: the goods leave both warehouses and its papers say they were cancelled.
5. A storekeeper opens a paper: quantities, no price, and no link to the invoice.

## 5. Known limits and rollback

- **Invoices posted before the apply have no paper**, and none is made for them. Their returns and cancels work as before.
- **«استلام لاحق» is not in this release.** The kind `later` exists in the table and nothing writes it.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
