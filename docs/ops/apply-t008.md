# Applying the T008 migrations to production (batch 9)

Owner/controller runbook for the five migrations of branch `t008/cash-journals-months`: the warning before a payment takes a cash box or a
bank account below zero, the journals list by branch, the income statement's months in one read, the customer's phone and address on a
shared invoice and quote, and the member's view of a document for printing inside the app. It is modelled on `docs/ops/apply-t007c-request-id.md`. Nothing here is run by CI. Every check is read-only. The
release order (CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| batch | files | production before | production after |
|---|---|---|---|
| 9 (T008) | `20270122000009` to `20270122000013` (5 files) | `20270122000008` (101 ledger rows) | `20270122000013` (106 ledger rows) |

**Ledger counts.** The repository holds 100 migration files up to `20270122000008` and 105 up to `20270122000013`. Production has one old row,
`20261215174432`, with no file in the repository: **101 before, 106 after**. Anything else in P1 is a stop.

| # | apply file | md5 of the migration | what it does |
|---|---|---|---|
| 01 | `01_20270122000009_cash_checked_post.sql` | `7e2d3dd08d77ff7854f0005973167d8f` | new RPC `cash_checked_post` |
| 02 | `02_20270122000010_journal_list.sql` | `2df34314c7389038226389159499e1e4` | new RPC `journal_list` |
| 03 | `03_20270122000011_income_ranges.sql` | `badc6c01d307c55e3c83fb591bde31b6` | new RPC `report_income_ranges`, and one row in `private.rate_limit_rules` (30 a minute for one person) |
| 04 | `04_20270122000012_share_customer_contact.sql` | `90df67fdd9dca58b805a5a2ae31f5348` | `public_document_view(text)` redefined: the customer's phone and address on an invoice and a quote |
| 05 | `05_20270122000013_document_view.sql` | `1f645ac6ced61d98c3be5c0f5c56066d` | the body of `public_document_view` moves, unchanged, into the new `private.document_view_build`; new RPC `document_view` for a signed-in member |

The batch adds **4 public RPCs** (`scripts/rpc-signatures.json`: 191 → 195) and one private function, and gives **one** existing function a new body, with the same
signature and grants. **No table, column, policy, trigger, permission, error code or backfill; no existing business row is written.**

## 0. Order, and when

1. CI fully green on the final commit (db, db-upgrade, types-drift, rpc-signatures, e2e, bundle-size).
2. §1 on production; P2 must give the expected md5.
3. Apply the 5 files **in order, one Run per file** (§2), then §3.
4. **Apply all five BEFORE the Vercel deploy, never after.** On the database as it is now the new app would find three functions missing: every
   payment, posted sale, sale return, journal and payroll payment of its screens fails and records nothing, the journals list fails, and the
   dashboard says that its months could not be read. The till does not use them and goes on.
5. **The other way round is safe:** the build now in production works on the full batch. Of the 317 functions only
   `public_document_view` changes, and its share page reads the customer's keys by name, so it does not show the two new ones. It posts
   payments through the old functions, which ask nothing: **the warning starts with the deploy**, and a page opened before it does not warn
   until it is reloaded. No screen of this release uses `document_view`: PR #62 does afterwards.
6. **File 04 discloses from the moment it is applied.** Whoever holds a live link to an invoice or a quote can read the customer's phone and
   address in the answer of the API, older links too, and sees them on the page after the deploy. This is the owner's decision of 2026-12-23.
7. Supabase advisors (security and performance) after the apply, then the smoke test of §4.

**Locks.** Catalog rows only, and one insert into `private.rate_limit_rules`; no lock on a business table. Each file took under 15 ms on the
local harness and sets `lock_timeout = '5s'`. A quiet window is not needed; still take a dump first (`docs/ops/backup-restore.md` §1).

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;                          -- 101, '20270122000008'

-- P2 THE REDEFINITION PRE-CHECK. A different md5: STOP. Another migration or a dashboard edit changed the function and files 04 and 05 would undo it.
select md5(prosrc), prosecdef, proconfig from pg_proc where oid = 'public.public_document_view(text)'::regprocedure;
-- 335112540cb64f66762c725f0179dae7, true, {search_path="",statement_timeout=5s}

-- P3 no name collisions
select proname from pg_proc where proname in ('cash_checked_post', 'journal_list', 'report_income_ranges', 'document_view', 'document_view_build');   -- 0 rows
select * from private.rate_limit_rules where scope = 'rpc:report_income_ranges';                    -- 0 rows

-- P4 the functions cash_checked_post calls, with their arguments
select p.oid::regprocedure::text from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('voucher_post',
  'voucher_cancel', 'supplier_payment_post', 'advance_create', 'payroll_run_pay', 'purchase_invoice_post', 'sales_invoice_post',
  'sales_return_post', 'journal_post', 'journal_reverse') order by 1;
-- advance_create(uuid,jsonb)
-- journal_post(uuid,uuid)
-- journal_reverse(uuid,uuid,text)
-- payroll_run_pay(uuid,uuid,uuid,uuid[])
-- purchase_invoice_post(uuid,uuid,uuid)
-- sales_invoice_post(uuid,uuid,jsonb)
-- sales_return_post(uuid,jsonb,jsonb)
-- supplier_payment_post(uuid,jsonb)
-- voucher_cancel(uuid,uuid,text)
-- voucher_post(uuid,uuid)

-- P5 baseline to compare after
select proname from pg_proc
 where pronamespace = 'public'::regnamespace and has_function_privilege('anon', oid, 'EXECUTE');    -- only public_document_view
```

**P6 schema fingerprint (controller).** Run the query of §3 A2 now. The local reference at `20270122000008` (equal to the «after» values of
`apply-t007c-request-id.md` §3):

| part | count | fingerprint |
|---|---|---|
| F1 functions | 317 | `64b6c394a3c842dca7f98c56d1556e31` |
| F2 columns | 1669 | `07718f1baba0e09733c38e1a34247353` |
| F3 policies+triggers | 351 | `99016cb11703dee55943302cf3e8f7f3` |

Different: do not apply until the difference is found.

## 2. The apply (self-checking apply files)

Each apply file is one `do` block: the migration's text byte for byte, the guards, `execute`, and the ledger row, in one transaction. It
applies whole or not at all, and refuses a second Run, an altered or cut text, and a wrong order (messages: `apply-t007b-migrations.md` §2).

1. **Build the files** (controller, at the commit being applied, outside the repo; no one glob names these five, so they are copied first):
   ```
   mkdir -p /path/outside/the/repo/t008
   cp supabase/migrations/20270122000009_*.sql supabase/migrations/2027012200001[0-3]_*.sql /path/outside/the/repo/t008/
   node scripts/ops/build-apply-files.mjs --glob '/path/outside/the/repo/t008/*.sql' --prev 20270122000008 \
       --out /path/outside/the/repo/t008-apply --label T008
   ```
   Expect exactly 5 lines with the md5 of the table above.
2. **Run them** (owner, Supabase → SQL editor, production project), each WHOLE and in its own Run (about 17, 11, 6, 24 and 27 KB): `Success. No rows returned`.
3. §3. If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

**If it stops between two files** (an error, a closed window, another day), do not repeat §1: P1, P2, P3 and P6 rightly differ once a file is in.
A file that failed left nothing of itself. Read where it stands:

```sql
select count(*), max(version) from supabase_migrations.schema_migrations;
```

Find that `max(version)` in this table and check the rest of its row: P2 is the md5 of `public_document_view`, P3 the functions found and the
rows of `rate_limit_rules`, P6 the count and fingerprint of F1.

| applied so far | P1 | P2 | P3 | P6, F1 functions | go on with |
|---|---|---|---|---|---|
| none | 101, `20270122000008` | `335112540cb64f66762c725f0179dae7` | none; 0 rows | 317 `64b6c394a3c842dca7f98c56d1556e31` | 01 |
| 01 | 102, `20270122000009` | the same | `cash_checked_post`; 0 rows | 318 `c580f86dd959837b4fa69652ccbc20d6` | 02 |
| 01, 02 | 103, `20270122000010` | the same | + `journal_list`; 0 rows | 319 `a8b09b6f0f3bbd7c88c6a2dae7c03228` | 03 |
| 01 to 03 | 104, `20270122000011` | the same | + `report_income_ranges`; 1 row | 320 `7f3ba9289ab2f8d66ea91b670ebea623` | 04 |
| 01 to 04 | 105, `20270122000012` | `7dda3eb259667c18186c11e32ce7f1ee` | the same three; 1 row | 320 `a19df28fd9514d6fcf31f2108289433f` | 05 |
| all five | 106, `20270122000013` | `925af757d0f0817d1f43b2c9db6b4e45` | + `document_view`, `document_view_build`; 1 row | 322 `8c450f22acdf634be4493af49273b81f` | §3 |

P4, P5 and P6's F2 and F3 are the same in every row, as written in §1. **The whole row agrees: it is only half applied, run the next file. Any
part of it does not: something else changed the database. Stop and find it, run nothing.** The app now in production works on every row of the
table; the new app waits for the last one (§0 step 4).

Done on the local harness with these very files: file 02 first refused, an altered text refused, all five applied in order, a second Run
refused, and the schema `pg_dump` and the fingerprint equal to a database migrated normally.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;                          -- 106, '20270122000013'

-- A2 schema fingerprint (controller; the same query as P6)
select 'F1 functions' as part, count(*) as n, md5(string_agg(x, E'\n' order by x collate "C")) as fingerprint from (
  select n.nspname || '.' || p.proname || '/' || p.pronargs || ' ' || md5(p.prosrc) || ' ' || p.prosecdef || ' '
         || coalesce(array_to_string(p.proconfig, ','), '') as x
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('public', 'private')
     and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')) s
union all
select 'F2 columns', count(*), md5(string_agg(x, E'\n' order by x collate "C")) from (
  select c.table_schema || '.' || c.table_name || '.' || c.column_name || ' ' || c.data_type || ' ' || c.is_nullable as x
    from information_schema.columns c where c.table_schema in ('public', 'private')) s
union all
select 'F3 policies+triggers', count(*), md5(string_agg(x, E'\n' order by x collate "C")) from (
  select 'policy ' || schemaname || '.' || tablename || '.' || policyname || ' ' || cmd as x from pg_policies where schemaname in ('public', 'private')
  union all
  select 'trigger ' || n.nspname || '.' || c.relname || '.' || t.tgname || ' ' || t.tgenabled::text from pg_trigger t
   join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
   where not t.tgisinternal and n.nspname in ('public', 'private')) s
order by 1;
-- F1 functions          322   8c450f22acdf634be4493af49273b81f
-- F2 columns            1669  07718f1baba0e09733c38e1a34247353   (unchanged)
-- F3 policies+triggers  351   99016cb11703dee55943302cf3e8f7f3   (unchanged)

-- A3 the six functions
select proname, md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth,
       has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc
 where proname in ('cash_checked_post', 'journal_list', 'report_income_ranges', 'public_document_view', 'document_view', 'document_view_build') order by 1;
-- cash_checked_post     a19f99d94da61dcc560c28ce31ee6098  t  t  f
-- document_view         47f848f2144635e9366cbde2862e944d  t  t  f
-- document_view_build   3d7b119b18b73a119938ddbff93faaf9  t  f  f
-- journal_list          0a9c2382966eb17a7d66e1553a8b6d31  t  t  f
-- public_document_view  925af757d0f0817d1f43b2c9db6b4e45  t  f  t
-- report_income_ranges  88c0c68641fc55e1676f26912460e197  t  t  f

-- A4 the allowance
select max_hits, window_seconds from private.rate_limit_rules where scope = 'rpc:report_income_ranges';   -- 30, 60
-- A5 = P5 (only public_document_view)
```

**No posted figure changes.** On the local harness, 60,002 entries and 273,004 lines: every row of both tables and the answer of every
financial report, for four members and six filters, are the same before and after the five files.

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. «دفعت مصروف» with an amount larger than the box: «الرصيد لا يكفي» with the balance, the amount and what is left. «ارجع»: nothing is recorded.
   Press Escape instead: the same, and on a new voucher what was typed stays. Again, «سجّل رغم ذلك»: recorded once; the audit log has «تأكيد دفع برصيد تحت الصفر» with the user's name.
2. An expense the box holds: recorded with no question.
3. The journals list with one branch chosen in the shell shows that branch's entries; with every branch, all of them.
4. The owner's dashboard: the months and the two periods are drawn, and equal the income statement of the same dates.
5. Share an invoice of a customer who has a phone and an address: the link shows both. A return's and a receipt's link shows neither.

## 5. Known limits and rollback

- **It warns, it does not control.** The functions inside `cash_checked_post` can still be called by themselves, and then nothing is asked.
- **It counts the money that is in.** The balance is that of the company's today, as on the cash screen, or of the document's own date when it is
  later: a receipt dated ahead does not cover a payment of today, and a payment already posted for a later day is not taken off today's.
- **The audit row of a confirmed one holds the balances.** They are its purpose. A member with `audit.view` reads them even when the owner took
  `inventory.cost.view` away from him and the question itself hides them; by default every role with `audit.view` has both.
- **The dashboard's months share one limit of 15 s.** They are read in one call, one after another, where each had its own limit before. If a very
  large company passes it, the months and both comparisons are missing together and the page says so; nothing else of the page is touched.
- **Not asked at all:** the till (a shift is uploaded after the fact), and the cancel of a posted sale invoice, which has no screen.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can be rolled back in Vercel to the previous build at any time: it works on
  the new database (§0 step 5), without the warning. To stop showing the phone and address, a new reviewed migration takes them out
  of `private.document_view_build`; rolling the app back hides them on the page and not in the API's answer.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5; build them again.
