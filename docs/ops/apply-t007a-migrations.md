# Applying the T007a migrations to production (batch 6)

Owner/controller runbook for the first half of branch `feat/t007` (T007a: the seller as issued, the buyer's identity on share links, the
one correction of a legacy 0% tax, POS prints, stock on hand, «new» forms that open empty). Nothing here is run by CI. Every check is
read-only. The apply uses **self-checking apply files** pasted into the Supabase SQL editor (§2); the staging method of
`docs/ops/apply-t004-migrations.md` §2 and the CLI's `db push` are not used. The release order (CI, apply, merge, deploy, smoke) is
`docs/ops/production-deploy.md`, written for T005. For this batch read it as follows:

- **Applies:** A1, A3 (with this runbook's §1 in place of apply-t005's), A4, A5; C with **these 3 files**, this runbook's §2 and §3; D1–D2
  (merge only after file 03 is applied and §3 passed); F with this runbook's §4 in place of its list; G1 and G6.
- **Does not apply:** A2 (perf run: optional, no hot path changed), B (settings already done), D0, E (TOTP and the first admin sign-in
  were T005's), G5 (there is no staging schema in this method).

| batch | files | production before | production after |
|---|---|---|---|
| 6 (T007a) | `20270122000001` … `20270122000003` (3 files) | `20270121000008` (93 ledger rows) | `20270122000003` (96 ledger rows) |

The files, in the order they are applied. `md5` is the md5 of the migration file at the commit being applied; each apply file refuses to
run unless the text pasted into it has exactly this md5 (§2). A file whose md5 differs from this table was changed after the runbook was
written: stop and ask.

| # | apply file | md5 of the migration | runs only after | what it does |
|---|---|---|---|---|
| 01 | `01_20270122000001_seller_snapshot.sql` | `33d0c2f8bdc5dc47da2d7992100a610d` | `20270121000008` | `seller_snapshot` on 6 document tables, trigger `party_snapshot_seller`; **backfill A1-SELLER (company name only) under `ACCESS EXCLUSIVE` on the 6 tables**; `public_document_view` reads the stamp |
| 02 | `02_20270122000002_share_buyer_identity_rule.sql` | `0b892064d0ec54be6417ecb4c0d1cbda` | `20270122000001` | `public_document_view` only: the buyer's tax number and registration only on a sales invoice link of a company customer; the seller built from named keys. No data change |
| 03 | `03_20270122000003_acc_tax_kind_correct.sql` | `fda8d6f55a61c33ad6afe50980743d7d` | `20270122000002` | `taxes.kind_corrected_at` / `kind_corrected_by` (no backfill); new RPC `tax_kind_correct` |

The batch adds **1 public RPC** (`scripts/rpc-signatures.json`: 187 → 188: `tax_kind_correct`; `docs/trd/03-rpc-catalog.md`), 1 private
trigger function (`private.seller_snapshot_stamp`), 8 columns on existing tables, 6 triggers, no table, no permission, no error code and no
storage bucket. No existing signature changes. Only file 01 changes existing rows.
No file creates a table, so none needs the restrictive `mfa_aal2` policy that `20270121000008` put on every public table with RLS;
no file redefines `private.authorize` (the one function `20270121000008` redefined).

## 0. Order, and when

1. CI fully green on the final commit (db, db-upgrade — it re-runs the A1-SELLER backfill and requires six `UPDATE 0` — types-drift, e2e,
   bundle-size).
2. §1 on production; **P2 must be 0** (or the owner's written decision, see P2).
3. Apply the 3 files **in order, one Run per file** (§2), then §3.
4. **Apply all 3 files before the Vercel deploy.** The new app reads `taxes.kind_corrected_at` with every tax list (the taxes page and the
   tax pickers of the forms) and calls `tax_kind_correct`: on a database without file 03 those pages fail. The other way round is safe:
   the old app keeps working on any prefix of the batch (every change is additive; `public_document_view` returns the same keys; the old
   app never reads the new columns; an old till ignores nothing it needs). Merge and deploy right after file 03 and §3.
5. Supabase advisors (security and performance) on production after the apply (controller), then the smoke test of §4.

**Quiet window.** Production today: 1 company, its profile empty, no tax defined, a handful of documents (P3 gives the exact numbers).
Every block holds its locks for milliseconds. Still apply in a short quiet hour — about 15 minutes, no sale being made at the counter or in
the back office: P3 and P8 again just before file 01 (A5 compares with that P3), the three files back to back, §3, then the deploy. Every file sets `set local lock_timeout =
'5s'`: a file that meets a long transaction stops, nothing of that file stays, and the same file is run again. Take a dump first
(`docs/ops/backup-restore.md` §1).

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger: production is at 20270121000008 (members' two-step, merged from main and applied 2026-12-20 after batch 5) and nothing
--    is newer. The local harness has 92 rows at this version (one per migration file); production has 93 (controller's count of 2026-12-20)
select max(version) from supabase_migrations.schema_migrations;                                   -- = '20270121000008'
select count(*) from supabase_migrations.schema_migrations;                                        -- 93
select version from supabase_migrations.schema_migrations where version > '20270121000008';      -- 0 rows

-- P2 THE IDENTITY PRE-CHECK. Backfill A1-SELLER stamps every document issued before file 01 with the company's NAME ONLY (owner's
--    decision: an old document keeps the look it had; the profile was empty when it was issued). That is true only while no company has
--    filled its profile since T006 (20270121000003) was applied. A company that already filled it would see its old documents' share
--    pages lose the legal name, tax number, registration and address they show today (they read the live profile until file 01).
select count(*) from public.companies
 where coalesce(legal_name, name_en, tax_number, commercial_registration, address, city, country, phone, email) is not null;
                                                                                                    -- 0
--    Not 0: STOP. Do not apply file 01. The owner decides (for example: accept name-only for the old documents, or a reviewed migration
--    that stamps that company's profile instead); the decision is written in the release log before anything is applied.

-- P3 the size of the backfill (run it again immediately before file 01 and save THOSE numbers: §3 A5 compares with them; a document
--    issued in between would otherwise make A5 differ)
select 'sales_invoices' as tbl, count(*) from public.sales_invoices where posted_at is not null
union all select 'sales_returns', count(*) from public.sales_returns
union all select 'sales_quotes', count(*) from public.sales_quotes where status <> 'draft'
union all select 'purchase_orders', count(*) from public.purchase_orders where status not in ('draft', 'cancelled')
union all select 'vouchers', count(*) from public.vouchers where posted_at is not null
union all select 'payroll_runs', count(*) from public.payroll_runs where approved_at is not null or status = 'paid'
union all select 'taxes', count(*) from public.taxes;
-- Today: a few dozen rows in all, taxes 0. A total of several hundred thousand: stop and read the lock note below.

-- P4 no name collisions: the columns, functions, triggers, constraints and index the batch creates
select table_name, column_name from information_schema.columns
 where table_schema = 'public' and (table_name, column_name) in (('sales_invoices','seller_snapshot'), ('sales_returns','seller_snapshot'),
   ('sales_quotes','seller_snapshot'), ('purchase_orders','seller_snapshot'), ('vouchers','seller_snapshot'),
   ('payroll_runs','seller_snapshot'), ('taxes','kind_corrected_at'), ('taxes','kind_corrected_by'));         -- 0 rows
select p.pronamespace::regnamespace, p.proname from pg_proc p
 where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
   and p.proname in ('tax_kind_correct', 'seller_snapshot_stamp');                                 -- 0 rows
select tgname from pg_trigger where not tgisinternal and tgname = 'party_snapshot_seller';         -- 0 rows
select conname from pg_constraint where conname like '%seller_snapshot%' or conname like 'taxes_kind_corrected%';   -- 0 rows
select indexname from pg_indexes where schemaname = 'public' and indexname = 'taxes_kind_corrected_by_idx';        -- 0 rows

-- P5 no overloads now (file 02 and 01 replace public_document_view(text) by name)
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows

-- P6 baselines to compare after: anon may execute only public_document_view; RLS forced on every public table
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- only public_document_view
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- save

-- P7 no trigger is disabled today on the six tables whose triggers file 01 switches off around its backfill
select tgrelid::regclass, tgname from pg_trigger
 where not tgisinternal and tgenabled = 'D' and tgrelid in ('public.sales_invoices'::regclass, 'public.sales_returns'::regclass,
   'public.sales_quotes'::regclass, 'public.purchase_orders'::regclass, 'public.vouchers'::regclass, 'public.payroll_runs'::regclass);
                                                                                                    -- 0 rows

-- P8 nothing long-running that the locks would wait on (run it again just before file 01)
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows

-- P9 who runs the files
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');   -- postgres, false, 17.x

-- P11 the anonymous reader on real data: the OLDEST live share link of each document type in use, read through
--    public_document_view. The token is selected inside the query: never paste a token into the repository or a chat. Each call counts
--    one hit against that link's rate limit (private.hit); nothing else is written. Keep the rows in the release log (they show the
--    company and buyer names: keep them out of the repository); §3 A7 runs the same query and compares.
select l.document_type, l.created_at,
       md5((x.v - 'company' - 'customer' - 'supplier')::text) as rest_md5,
       x.v -> 'company' as company, coalesce(x.v -> 'customer', x.v -> 'supplier') as buyer
  from (select distinct on (s.document_type) s.document_type, s.token, s.created_at
          from private.share_links s
         where s.revoked_at is null and (s.expires_at is null or s.expires_at > now())
         order by s.document_type, s.created_at, s.id) l
  cross join lateral (select public.public_document_view(l.token) as v) x
 order by 1;                                                       -- one row per type in use; save every column
```

**P10 schema fingerprint (controller).** Run the fingerprint query of §3 A2 on production now. The local reference (every migration up to
and including `20270121000008` on the local harness, commit of this runbook) is:

| part | count | fingerprint |
|---|---|---|
| F1 functions | 309 | `664ca992a6f5a046ae21d5e90e8d7dd7` |
| F2 columns | 1652 | `10f75e1c2b3b1381a7f52be1638845b8` |
| F3 policies+triggers | 345 | `ec6cb4376ecf956a41215a2f4b51c32e` |

Equal: production is exactly the repository at `20270121000008`, and the same query after the apply must give the §3 values. Different:
production has something the repository does not (or lacks something): do not apply until the controller has found the difference (dump
the inner rows of the differing part on production and on the local reference and compare). The query reads catalog names and source
texts only; it is independent of the search path and of the Postgres version (production 17, harness 16): it uses no deparsed expression.

**Lock time.** Files 02 and 03 replace a function or add two nullable columns: milliseconds. File 01 writes existing rows:

| file | statement | lock | cost |
|---|---|---|---|
| 01 | `add column seller_snapshot jsonb check (...)` on 6 tables, the triggers off, backfill A1-SELLER (six UPDATEs), the triggers on, `public_document_view` replaced | **`ACCESS EXCLUSIVE` on `sales_invoices`, `sales_returns`, `sales_quotes`, `purchase_orders`, `vouchers`, `payroll_runs`, held until the file commits** (through the backfill and the function replacement) | milliseconds on today's data; in the order of M7 (`20270121000007`: about 0.1 ms per posted sales invoice on the local harness) |
| 03 | `taxes add column ... , add constraint ... foreign key (company_id, kind_corrected_by) references company_members` | `ACCESS EXCLUSIVE` on `taxes`, `SHARE ROW EXCLUSIVE` on `company_members` | one scan of `taxes` (0 rows today) |

While file 01 runs, sales, POS uploads, receipts, purchase orders and payroll wait on the six tables; a writer that waits longer than the
app's timeout fails and retries; none loses data. The till keeps selling offline. If file 01 stops on `lock_timeout` (a long transaction
held one of the tables), nothing of it stays: run P8, then file 01 again. Rule of thumb for later, larger runs (not measured on
production): at 100,000 posted sales invoices file 01 holds the six tables for about 10 s — choose the quiet hour accordingly; at a
million, stop and ask (split the backfill).

## 2. The apply (self-checking apply files)

Each apply file is ONE `do $mzapply$ ... $mzapply$` block: the migration's text, byte for byte, in a dollar-quoted literal
(`$MZT0001$ ... $MZT0001$`, the number is the file's position), then the guards, `execute` of the text and the ledger row, in one
transaction. It **applies whole or not at all**. It refuses to run, and changes nothing, when:

| the SQL editor says | meaning | do |
|---|---|---|
| `هذا الملف مطبّق من قبل (<version>). لا تُعِد تشغيله؛ انتقل إلى الملف التالي` | the ledger already has this version: a second Run | nothing: go on with the next file |
| `النص غير مكتمل (md5 …). أعد نسخ الملف NN كاملًا` | the pasted text is not the migration (cut short, altered, line ends changed) | paste the whole file again; never edit it by hand |
| `الترتيب خاطئ: المتوقع قبل هذا الملف <prev> والموجود <max>` | a file was skipped, or the wrong file was opened | run the file the message names as missing first |
| `canceling statement due to lock timeout` | a long transaction held a table (P8) | P8, then the same file again |
| `deadlock detected` (file 01: it takes `ACCESS EXCLUSIVE` on six tables one after another, and a writer held one of them while waiting for another) | the file was rolled back whole; nothing of it stays | P8, then the same file again |
| anything else | the migration itself failed | stop; production stays at the previous file; send the message to the controller |

1. **Build the files** (controller, on a machine with the repo, at the commit being applied; the output directory is outside the repo):
   ```
   node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270122*.sql' --prev 20270121000008 \
       --out /path/outside/the/repo/t007a-apply --label T007a
   ```
   Expect exactly 3 lines, the md5 of each equal to the table above, prev `20270121000008`, `20270122000001`, `20270122000002`. The
   generator refuses a migration whose text holds one of the dollar-quote tags it would use, or a carriage return; its unit test is
   `scripts/__tests__/build-apply-files.test.mjs`. Before the files go to the owner, the controller runs them on the local harness (a
   database at `20270121000008` with that version in the ledger, the three files with `psql` in order, a re-run of each refused, the
   fingerprint equal to a database migrated normally) — the T007 Task 8 report records that run.
2. **Run them** (owner, Supabase → SQL editor, production project): open a new query, paste the WHOLE of `01_…sql`, Run. Expected:
   `Success. No rows returned`. Then `02_…sql`, then `03_…sql`, each in its own Run. If file N is refused, stop and read the table above;
   production stays at N-1 and the old app keeps working.
3. §3. If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 3. After the apply (read-only)

```sql
-- A1 ledger (Supabase list_migrations shows 20270122000003 last)
select version, name from supabase_migrations.schema_migrations where version > '20270121000008' order by 1;
                                -- 3 rows: 20270122000001 seller_snapshot, 20270122000002 share_buyer_identity_rule, 20270122000003 acc_tax_kind_correct
select count(*), max(version) from supabase_migrations.schema_migrations;                            -- P1's count + 3 (96), '20270122000003'

-- A2 schema fingerprint (controller; the same query as P10)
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
-- F1 functions          311   9420850bbf2f494f94ee5a75584773b6
-- F2 columns            1660  038c39402f56616eaa0138ec2e4ff857
-- F3 policies+triggers  351   99016cb11703dee55943302cf3e8f7f3
-- (the local reference: the harness after the three apply files, identical to the harness after the three migrations applied normally)

-- A3 the three functions the batch writes: source md5, definer, settings; authenticated / anon
select n.nspname || '.' || p.proname as fn, md5(p.prosrc), p.prosecdef, p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth, has_function_privilege('anon', p.oid, 'EXECUTE') as anon
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('public','public_document_view'), ('public','tax_kind_correct'), ('private','seller_snapshot_stamp'))
 order by 1;
-- private.seller_snapshot_stamp  d69f629fb1cc908aacf7ca73225ac4da  t  {search_path=""}                        f  f
-- public.public_document_view    0d38df815a1d6d837846147efa96e72f  t  {search_path="",statement_timeout=5s}  f  t   (anon only, as before)
-- public.tax_kind_correct        4350a7984852756a50568e23444bf934  t  {search_path=""}                        t  f
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = P6: only public_document_view
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- = P6

-- A4 the columns, the six triggers on, and no trigger left disabled by the backfill
select count(*) from information_schema.columns
 where table_schema = 'public' and (table_name, column_name) in (('sales_invoices','seller_snapshot'), ('sales_returns','seller_snapshot'),
   ('sales_quotes','seller_snapshot'), ('purchase_orders','seller_snapshot'), ('vouchers','seller_snapshot'),
   ('payroll_runs','seller_snapshot'), ('taxes','kind_corrected_at'), ('taxes','kind_corrected_by'));         -- 8
select count(*) from pg_trigger where not tgisinternal and tgname = 'party_snapshot_seller' and tgenabled = 'O';   -- 6
-- the P7 query again                                                                                              -- 0 rows

-- A5 the backfill: nothing left for a second run (CI's db-upgrade proved the second run is UPDATE 0; these are the same WHERE clauses,
--    read-only), every issued document has its seller, and the stamp is the company's name only
select 'sales_invoices' as tbl, count(*) from public.sales_invoices where seller_snapshot is null and posted_at is not null
union all select 'sales_returns', count(*) from public.sales_returns where seller_snapshot is null
union all select 'sales_quotes', count(*) from public.sales_quotes where seller_snapshot is null and status <> 'draft'
union all select 'purchase_orders', count(*) from public.purchase_orders where seller_snapshot is null and status not in ('draft', 'cancelled')
union all select 'vouchers', count(*) from public.vouchers where seller_snapshot is null and posted_at is not null
union all select 'payroll_runs', count(*) from public.payroll_runs where seller_snapshot is null and (approved_at is not null or status = 'paid');
                                                                   -- 6 rows, every count 0
select (select count(*) from public.sales_invoices where seller_snapshot is not null) as si,
       (select count(*) from public.vouchers where seller_snapshot is not null) as vouchers,
       (select count(*) from public.payroll_runs where seller_snapshot is not null) as runs;       -- = P3 as re-run just before file 01
                                                                   --   (more only if a document was issued after file 01: at least P3)
select count(*) from (
  select seller_snapshot s, company_id from public.sales_invoices union all select seller_snapshot, company_id from public.sales_returns
  union all select seller_snapshot, company_id from public.sales_quotes union all select seller_snapshot, company_id from public.purchase_orders
  union all select seller_snapshot, company_id from public.vouchers union all select seller_snapshot, company_id from public.payroll_runs) x
  join public.companies c on c.id = x.company_id
 where x.s is not null and (x.s ->> 'name' is distinct from c.name or jsonb_strip_nulls(x.s) - 'v' - 'name' <> '{}'::jsonb);
                                                                   -- 0 (P2 was 0: every stamp is {v, name} with every other key null;
                                                                   --    run it right after the apply: a document issued later carries the profile)

-- A6 the tax correction mark: nothing set by the migration
select count(*) from public.taxes where kind_corrected_at is not null or kind_corrected_by is not null;           -- 0

-- A7 the anonymous reader on the same links: run the P11 query again (it picks the same oldest live link of each type) and compare:
--    * rest_md5: EQUAL for every row (everything but the seller and the buyer is unchanged: type, branch, document, lines, payments,
--      allocations, the payslip's employee). A different rest_md5 is a stop: compare the two answers before the deploy. (The document's
--      own status can change if someone paid or cancelled it in between: that is why the window is quiet.)
--    * company: the same ten keys with the same values (P2 was 0: the profile was empty, the stamp is the name only); now built from the
--      document's seller_snapshot instead of the live row.
--    * buyer: the same name. tax_number and commercial_registration are GONE except on a sales_invoice of a customer of type 'company'
--      (as issued); a purchase_order's supplier is {name} only. Anything else differing is a stop.
```

Then: Supabase advisors (security, performance) on production; any new finding goes to the owner before the deploy is announced.

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

The by-hand form of the e2e `e2e/seller-identity.spec.ts` (Task 3), then the rest of T007a:

1. **Before** filling anything: one back-office sales invoice and one till sale (online, so it uploads). Share both links; open each in a
   private window: the seller shows the company name only.
2. Fill the company profile (legal name, tax number). Wait about a minute and reopen the till (its cache takes the profile).
3. The two links of step 1 still show the name only; the till's reprint of the step-1 sale prints the name only.
4. A new till sale prints the legal name and «الرقم الضريبي: …»; its link (after upload) shows them.
5. Change the profile again (for example the tax number): the reprint of step 4 and its link keep the first profile.
6. A sales invoice to a customer of type «شركة» with a tax number: the link shows the buyer's tax number. The same for an individual
   customer, a quote, a return or a receipt: the buyer's name only. A purchase order link: the supplier's name only.
7. Inventory → items: the on-hand column; an item page: the quantity per warehouse; with a branch chosen in the switcher, opening an item
   from the list or from the search keeps the branch.
8. «New» forms: create a sales invoice, go back through the side menu and «جديد» again: the form opens empty.
9. Accounting → taxes: there is no tax today, so no «correct the kind» action shows. (When a 0% tax exists, the action appears only on a
   standard 0% tax not yet corrected.)
10. `audit.log` of the test company: the expected events, nothing unexpected.

## 5. Known limits and what to tell the owner before the apply

- **Name only on old documents.** Every document issued before file 01 keeps the company's name as its seller, nothing more (P2 makes
  sure no filled profile is lost). Documents issued after file 01 carry the full profile as it was on their day.
- **A purchase order sent and then cancelled before file 01 is not stamped** (M7's condition excludes cancelled orders): its share page
  keeps reading the live profile.
- **POS reprints.** A till invoice stored on a device by a build older than this release prints the name only for the seller and the
  buyer when it is reprinted (the older build kept neither). A till invoice is stamped by the server at its upload: if the profile
  changes between the sale and the upload, the share link can differ from the paper (accepted limit; the device's printed seller is
  never uploaded).
- **Buyer identity on old links.** An existing non-cash customer typed «شركة» (company) keeps the tax number and commercial registration
  on the share links of the invoices already issued to him (the rule reads the type the invoice was issued with). Returns, quotes,
  receipts and purchase orders stop showing the buyer's numbers on their links, old ones included.
- **The till paper differs from the share link for an individual.** The till prints the buyer's tax number and commercial registration
  for ANY non-cash customer who has them, an individual included (`src/pos/client-service.ts` `shownCustomer`, `receiptBuyer`); the share
  link shows them only on a sales invoice of a customer of type «شركة».
- **A tax kind correction rewrites past tax reports.** After `tax_kind_correct` turns a 0% «standard» tax into «zero» or «exempt»,
  `report_tax` classifies every line of that tax by the new kind, in past periods too, including a period whose return was already
  filed. No amount changes, only the standard / zero / exempt split of the supplies. Tell the merchant before he corrects a tax.
- **No rollback by migration.** No file has a down migration (`docs/ops/rollback.md`):
  - a file that is refused or fails leaves nothing of itself; production stays at the previous file and the old app keeps working on it.
    Do not deploy the new app until all 3 files are in (§0 step 4);
  - after the apply, the app can be rolled back in Vercel (`rollback.md` §1): the old app works on the new database. Meanwhile the
    database trigger, not the app, still stamps every document it issues, so nothing is missing for the new app's return;
  - **but not while a till holds unsent sales made by the new build.** The new till stores the printed seller on each local invoice
    (`printedSeller`, `src/pos/client-service.ts`) and strips it before upload (`LOCAL_ONLY_KEYS` in `src/pos/protocol.ts`). The old build
    strips only `printedCustomer`, and the server refuses any invoice key it does not know (`private.pos_invoice_apply`,
    `20270112000006_pos_server.sql`: `VALIDATION_FAILED {field:'printedSeller', code:'unknown'}`). So after an app rollback every till
    invoice the new build saved and had not uploaded is refused at upload and becomes a rejected sync issue. **Before any app rollback,
    every till must have uploaded its queue** (the till shows nothing waiting; the POS review screen shows its sales); **otherwise keep
    those tills closed until the app is rolled forward again**, then open them online so they upload with the new build. A rejected issue
    of this kind cannot be fixed by «retry»: the stored payload still holds the key (refused again), and an edited payload without it is
    refused as `edit_not_allowed`. Discard it with a reason naming the device invoice number, and enter the same sale in the back office
    as a sales invoice (same customer, lines and payment) so the money and the stock are booked; check the shift's cash difference
    afterwards;
  - a wrong migration is answered by a new, reviewed migration (`rollback.md` §3). Do not drop `seller_snapshot` by hand: a stamp is the
    seller on the day of the document and cannot be rebuilt later. A restore (`rollback.md` §4) is for a disaster only.
- The apply files hold the migrations' text in full: they are built for this commit only. A migration changed after the files were built
  is refused by its own md5 guard; build the files again (§2 step 1).
