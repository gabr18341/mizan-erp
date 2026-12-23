# Applying the T007b migrations to production (batch 7)

Owner/controller runbook for the second half of branch `feat/t007`, shipped as `feat/t007b` (T007b: a customer's account statement as a
frozen share link, the «ذكّر بالدين» and «أرسل الرصيد» buttons that carry it, the alerts bell, Excel-friendly exports). It is modelled on
`docs/ops/apply-t007a-migrations.md` section for section: the apply method (§2), the schema fingerprint and the P/A check names are the
same. Nothing here is run by CI. Every check is read-only. The apply uses **self-checking apply files** pasted into the Supabase SQL
editor (§2). The release order (CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`; for this batch read it as follows:

- **Applies:** A1, A3 (with this runbook's §1 in place of apply-t005's), A4, A5; C with **these 2 files**, this runbook's §2 and §3; D1–D2
  (merge only after file 02 is applied and §3 passed); F with this runbook's §4 in place of its list; G1 and G6.
- **Does not apply:** A2 (perf run: optional, no hot path changed; `alerts_counts` was measured, see §1 «Cost»), B, D0, E, G5.

| batch | files | production before | production after |
|---|---|---|---|
| 7 (T007b) | `20270122000005`, `20270122000006` (2 files) | `20270122000004` (97 ledger rows) | `20270122000006` (99 ledger rows) |

**Ledger counts.** The repository holds 96 migration files up to and including `20270122000004` and 98 up to `20270122000006`; the local
harness has one ledger row per file, so 96 before and 98 after. Production has one old row, `20261215174432`, that has no file in the
repository, so its count is the repository's plus one: **97 before, 99 after**. Anything else in P1 is a stop.

The files, in the order they are applied. `md5` is the md5 of the migration file at the commit being applied; each apply file refuses to
run unless the text pasted into it has exactly this md5 (§2). A file whose md5 differs from this table was changed after the runbook was
written: stop and ask.

| # | apply file | md5 of the migration | runs only after | what it does |
|---|---|---|---|---|
| 01 | `01_20270122000005_share_customer_statement.sql` | `71d2df4740980fb5ae959699ee092db7` | `20270122000004` | `private.share_links.snapshot` + 2 checks, the type check gains `customer_statement` (**one `ALTER TABLE`, `ACCESS EXCLUSIVE` on `private.share_links`**); rate rule `rpc:share_statement`; redefines `share_check_args`, `share_doc_visible`, `share_link_create` and **`public_document_view`**. No data change |
| 02 | `02_20270122000006_alerts_counts.sql` | `ccbbcba291b081d1bfbc54ddf5e0de46` | `20270122000005` | new RPC `alerts_counts` (read-only counts for the bell); rate rule `rpc:alerts_counts`. Nothing redefined |

The batch adds **1 public RPC** (`scripts/rpc-signatures.json`: 188 → 189: `alerts_counts`), 1 column, 2 constraints (and one replaced), 2
rate rules; **no table, no policy, no permission, no error code, no backfill, no trigger**. No existing signature changes; four existing
functions get new bodies (file 01). No file creates a table, so none needs the restrictive `mfa_aal2` policy; no file redefines
`private.authorize`. Existing rows are not changed (`snapshot` is null on every existing link).

## 0. Order, and when

1. CI fully green on the final commit (db, db-upgrade, types-drift, e2e, bundle-size).
2. §1 on production; **P2 must give the expected md5 for every row** (another session redefined `public_document_view` once already: see P2).
3. Apply the 2 files **in order, one Run per file** (§2), then §3.
4. **Apply both files before the Vercel deploy.** Decided from the code, not guessed:
   - *App before file 01* (the worse case). The new app offers «ذكّر بالدين» (debts list) and «أرسل الرصيد» (customer statement page) with a
     statement link to a member who covers every branch. On a database without file 01, `share_link_create(…, 'customer_statement', …)` is
     refused by `private.share_check_args` (`VALIDATION_FAILED {field:'doc_type', code:'invalid'}`: reproduced on the local database at
     `20270122000004`). `src/features/sales/service.ts` `reminder` turns only `NOT_FOUND` into «no link», so the member sees the
     sentence «تعذّر تحديد العميل لهذا الكشف — حدّث الصفحة وأعد المحاولة» (`sales.share.linkError.VALIDATION_FAILED`: misleading) and **no
     WhatsApp message is prepared at all**; «أرسل الرصيد» (`StatementSend.tsx`) behaves the same. A member limited to some branches is not
     affected (he never asks for a link: the reminder goes as text). So: never before file 01.
   - *App after file 01 but before file 02.* The bell's read fails quietly: `alerts_counts` does not exist (PostgREST 404, code `UNKNOWN`),
     `src/features/alerts/repository.ts` returns `fail`, `alerts-cache.ts` `settleAlerts` shows no counts and keeps nothing, and
     `alerts-model.ts` `alertItems` then lists only the two items that do not come from the RPC (stale dollar rate, subscription ending).
     Members see no error. The costs: one failed server call after every page's idle callback (nothing is cached on a failure, so every
     navigation retries) and one `rpc failed` line per call in the Vercel logs. It is tolerable for minutes, never needed: file 02 is a
     few milliseconds.
   - *The other way round is safe:* the previous build keeps working on the full batch. It never offers a statement link, never calls
     `alerts_counts`, and every existing link type answers exactly as before (A7 compares md5 for md5).
   So: file 01, file 02, §3, then merge and deploy.
5. Supabase advisors (security and performance) on production after the apply (controller), then the smoke test of §4.

**Quiet window.** Production today: one real company, a handful of documents, a few dozen share links (P4 gives the exact number). Both files
hold their locks for milliseconds. Still apply in a short quiet hour of about 10 minutes: P2 and P7 again just before file 01, the two files
back to back, §3, then the deploy. Every file sets `set local lock_timeout = '5s'`: a file that meets a long transaction stops, nothing of
that file stays, and the same file is run again. Take a dump first (`docs/ops/backup-restore.md` §1).

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger: production is at 20270122000004 (T007a's third file, then PR #50 «share_buyer_ids_any_type») and nothing is newer.
--    The local harness has 96 rows at this version (one per migration file); production has one old row more (20261215174432, no file)
select max(version) from supabase_migrations.schema_migrations;                                   -- = '20270122000004'
select count(*) from supabase_migrations.schema_migrations;                                        -- 97
select version from supabase_migrations.schema_migrations where version > '20270122000004';      -- 0 rows

-- P2 THE REDEFINITION PRE-CHECK. File 01 redefines public_document_view from the body of 20270122000004 (the owner's change of
--    2026-12-20, released by another session while this batch was in progress). Applying file 01 over any other body would silently undo
--    whatever that body does. The same for the three share functions file 01 also redefines (their latest body is 20270120000009).
--    Measured on the local harness at 20270122000004:
select n.nspname || '.' || p.proname as fn, md5(p.prosrc), p.prosecdef, p.proconfig
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('public','public_document_view'), ('public','share_link_create'), ('private','share_doc_visible'),
                                  ('private','share_check_args'))
 order by 1;
-- private.share_check_args       ab3d10bff87da27540813cfa6cf8a62f  f  {search_path=""}
-- private.share_doc_visible      b1445f0d27622098561e2538ed1e8962  t  {search_path=""}
-- public.public_document_view    e040fa36564c7b14dd733349eeb0728d  t  {search_path="",statement_timeout=5s}
-- public.share_link_create       45479af496cb16b8d8b12a7cbfd3ed8e  t  {search_path=""}
--    Any md5 different: STOP. Another migration or a dashboard edit redefined that function after 20270122000004. Do not apply file 01.
--    The controller compares the production body with the repository's, and the migration is rebuilt on top of the newer body (and the
--    files rebuilt, §2 step 1) before anything is applied.

-- P3 no name collisions: what the two files create
select column_name from information_schema.columns where table_schema = 'private' and table_name = 'share_links' and column_name = 'snapshot';   -- 0 rows
select conname from pg_constraint where conrelid = 'private.share_links'::regclass and conname like 'share_links_snapshot%';                      -- 0 rows
select scope from private.rate_limit_rules where scope in ('rpc:share_statement', 'rpc:alerts_counts');                                          -- 0 rows
select p.pronamespace::regnamespace, p.proname from pg_proc p
 where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.proname = 'alerts_counts';                                     -- 0 rows
--    (rate_limit_rules' key is `scope`: a duplicate would also make file 01 or 02 fail and roll back whole.)
-- the type check file 01 drops and re-adds by name must exist as the repository has it (6 types; 'customer_statement' is not in it yet)
select conname, pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'private.share_links'::regclass and conname = 'share_links_document_type_check';
-- share_links_document_type_check  CHECK ((document_type = ANY (ARRAY['sales_invoice'::text, 'sales_return'::text, 'customer_receipt'::text,
--                                  'sales_quote'::text, 'purchase_order'::text, 'payslip'::text])))      (the same words; line breaks do not matter)

-- P4 the size of private.share_links, and what is in it (file 01 alters it under ACCESS EXCLUSIVE: see «Lock time»)
select document_type, count(*) filter (where revoked_at is null and (expires_at is null or expires_at > now())) as live, count(*) as total
  from private.share_links group by rollup (document_type) order by 1;
select pg_size_pretty(pg_total_relation_size('private.share_links'));
-- Today: a few dozen rows in all, a few hundred KB at most, no 'customer_statement'. Keep the rows in the release log (A7 and A4 compare).
-- Several hundred thousand rows or a very large size: stop and read «Lock time».

-- P5 no overloads now (files 01 and 02 replace or create functions by name)
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows

-- P6 baselines to compare after: anon may execute only public_document_view; RLS forced on every public table
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- only public_document_view
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- save (expected: no row)

-- P7 nothing long-running that the lock would wait on (run it again just before file 01)
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows

-- P8 who runs the files
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');   -- postgres, false, 17.x

-- P9 the anonymous reader on real data: the OLDEST live share link of each document type in use, read through public_document_view. The
--    token is selected inside the query: never paste a token into the repository or a chat. Each call counts one hit against that link's
--    rate limit (private.hit, 120 a minute per link); nothing else is written. md5 of the whole answer, then of its parts, so nothing
--    private is printed. Save every row in the release log; A7 runs the same query and compares.
select l.document_type, l.created_at,
       md5(x.v::text) as whole_md5,
       md5((x.v - 'company' - 'customer' - 'supplier')::text) as rest_md5,
       md5((x.v -> 'company')::text) as company_md5,
       md5(coalesce(x.v -> 'customer', x.v -> 'supplier')::text) as buyer_md5
  from (select distinct on (s.document_type) s.document_type, s.token, s.created_at
          from private.share_links s
         where s.revoked_at is null and (s.expires_at is null or s.expires_at > now())
         order by s.document_type, s.created_at, s.id) l
  cross join lateral (select public.public_document_view(l.token) as v) x
 order by 1;                                                       -- one row per type in use (a payslip's buyer_md5 is empty)
```

**P10 schema fingerprint (controller).** Run the fingerprint query of §3 A2 on production now. The local reference (every migration up to
and including `20270122000004` on the local harness, commit of this runbook) is:

| part | count | fingerprint |
|---|---|---|
| F1 functions | 311 | `3d6c5958ddf86cc50805d8309dc87f59` |
| F2 columns | 1660 | `038c39402f56616eaa0138ec2e4ff857` |
| F3 policies+triggers | 351 | `99016cb11703dee55943302cf3e8f7f3` |

Equal: production is exactly the repository at `20270122000004`, and the same query after the apply must give the §3 values. Different:
production has something the repository does not (or lacks something): do not apply until the controller has found the difference (dump
the inner rows of the differing part on production and on the local reference and compare). The query reads catalog names and source
texts only; it is independent of the search path and of the Postgres version (production 17, harness 16): it uses no deparsed expression.
(F2 equals T007a's «after» value and F1 does not: `20270122000004` changed one function body and no column.)

**Lock time.**

| file | statement | lock | cost |
|---|---|---|---|
| 01 | one `alter table private.share_links` (add column `snapshot`, drop and re-add the type check, 2 new checks), then `create or replace function` ×4 and one `insert` into `rate_limit_rules` | **`ACCESS EXCLUSIVE` on `private.share_links`, held until the file commits** | the three checks are validated by one scan of the table; adding a nullable column rewrites nothing. Measured on the local harness: **0.09 s for 500,000 links (192 MB)**; a few milliseconds for production's few dozen |
| 02 | `insert` into `rate_limit_rules`, `create function` | a row lock on a tiny table | milliseconds |

**What the anonymous share page does while file 01 runs.** `public_document_view` reads `private.share_links` (and writes the link's rate
counter), so a visitor who opens a link in those milliseconds **waits for the lock and then gets the normal answer**. Measured on the local
database: with the table locked for 8 s, an anonymous read started 1 s into the lock waited about 7 s and then answered correctly; it did
not fail. Two limits: (a) before file 01 gets its lock it waits for readers already inside (its `lock_timeout` is 5 s: if that is not
enough the file stops and nothing of it stays), and while it waits, new readers queue behind it; (b) a read that waits longer than the
project's own timeout for the anonymous role would fail with a timeout (the page then says «failed», and reloading works): not measured on
production; it cannot happen with milliseconds of lock. P7 shows that nothing long-running is there. A link already open in a customer's
browser is a rendered page and is not affected. A till does not read this table. Back-office writes never touch it except «share» buttons.

**Cost of `alerts_counts` (the bell).** It is read-only and runs once per page after idle, cached 10 minutes by the browser. Measured in
Task 11 on a company of 2,052 customers, 10,000 items and 97,000 journal lines: 147–164 ms for an owner; it is capped by the RPC's own
10 s `statement_timeout` and the rate rule (30 a minute per user). Production's company is far smaller. The owner confirms it from the app
(§4); it cannot be called from the SQL editor (see §3 A8).

## 2. The apply (self-checking apply files)

Each apply file is ONE `do $mzapply$ ... $mzapply$` block: the migration's text, byte for byte, in a dollar-quoted literal
(`$MZT0001$ ... $MZT0001$`, the number is the file's position), then the guards, `execute` of the text and the ledger row, in one
transaction. It **applies whole or not at all**. It refuses to run, and changes nothing, when:

| the SQL editor says | meaning | do |
|---|---|---|
| `هذا الملف مطبّق من قبل (<version>). لا تُعِد تشغيله؛ انتقل إلى الملف التالي` | the ledger already has this version: a second Run | nothing: go on with the next file |
| `النص غير مكتمل (md5 …). أعد نسخ الملف NN كاملًا` | the pasted text is not the migration (cut short, altered, line ends changed) | paste the whole file again; never edit it by hand |
| `الترتيب خاطئ: المتوقع قبل هذا الملف <prev> والموجود <max>` | a file was skipped, or the wrong file was opened | run the file the message names as missing first |
| `canceling statement due to lock timeout` | a long transaction held `private.share_links` (P7) | P7, then the same file again |
| anything else | the migration itself failed | stop; production stays at the previous file; send the message to the controller |

1. **Build the files** (controller, on a machine with the repo, at the commit being applied; the output directory is outside the repo):
   ```
   node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/2027012200000[56]_*.sql' --prev 20270122000004 \
       --out /path/outside/the/repo/t007b-apply --label T007b
   ```
   (The generator's glob allows wildcards in the file name only; `[56]` picks 000005 and 000006 and not the T007a files.) Expect exactly 2
   lines, the md5 of each equal to the table above, prev `20270122000004` and `20270122000005`. The generator refuses a migration whose text
   holds one of the dollar-quote tags it would use, or a carriage return. Before the files go to the owner, the controller runs them on the
   local harness (a database at `20270122000004` with that version in the ledger, the two files with `psql` in order, the wrong order and an
   altered text refused, a re-run of each refused, the schema `pg_dump` and the fingerprint equal to a database migrated normally): the
   T007 Task 17 report records that run.
2. **Run them** (owner, Supabase → SQL editor, production project): open a new query, paste the WHOLE of `01_…sql`, Run. Expected:
   `Success. No rows returned`. Then `02_…sql` in its own Run. If file N is refused, stop and read the table above; production stays at N-1
   and the old app keeps working.
3. §3. If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 3. After the apply (read-only)

```sql
-- A1 ledger (Supabase list_migrations shows 20270122000006 last)
select version, name from supabase_migrations.schema_migrations where version > '20270122000004' order by 1;
                                -- 2 rows: 20270122000005 share_customer_statement, 20270122000006 alerts_counts
select count(*), max(version) from supabase_migrations.schema_migrations;                            -- P1's count + 2 (99), '20270122000006'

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
-- F1 functions          312   942eaa609b083afe314cf3f7926abb82
-- F2 columns            1661  1f2c5f464255ff0d4a0f3ddfc4ffe0ef
-- F3 policies+triggers  351   99016cb11703dee55943302cf3e8f7f3
-- (the local reference: the harness after the two apply files, identical to the harness after the migrations applied normally. F3 is
--  unchanged: no policy and no trigger in this batch)

-- A3 the functions the batch writes (and two it must not touch): source md5, definer, settings; authenticated / anon
select n.nspname || '.' || p.proname as fn, md5(p.prosrc), p.prosecdef, p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth, has_function_privilege('anon', p.oid, 'EXECUTE') as anon
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname, p.proname) in (('public','alerts_counts'), ('public','public_document_view'), ('public','share_link_create'),
       ('public','share_link_revoke'), ('private','share_check_args'), ('private','share_doc_visible'), ('private','register_share_token'))
 order by 1;
-- private.register_share_token  abcb53fec26fe06d57ffe5679b495620  t  {search_path=""}                        f  f   (unchanged)
-- private.share_check_args      d1e99300215737e7f53d89733aa7b2fd  f  {search_path=""}                        f  f
-- private.share_doc_visible     cbfcf98377afd8c1f1c87c8c900cf13f  t  {search_path=""}                        f  f
-- public.alerts_counts          160acfae648388113dc7fce1f9fb9ea7  t  {search_path="",statement_timeout=10s} t  f   (authenticated ONLY)
-- public.public_document_view   335112540cb64f66762c725f0179dae7  t  {search_path="",statement_timeout=5s}  f  t   (anon ONLY, as before)
-- public.share_link_create      462ff0caaf3168737645564aa8b6c3ce  t  {search_path=""}                        t  f
-- public.share_link_revoke      20154ebb4cfa5f190a1c9988a67c66f0  t  {search_path=""}                        t  f   (unchanged)
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = P6: only public_document_view
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- = P6 (no new table)

-- A4 the column, the checks, and no statement link exists yet
select column_name, data_type from information_schema.columns
 where table_schema = 'private' and table_name = 'share_links' and column_name = 'snapshot';                      -- 1 row: snapshot, jsonb
select conname, pg_get_constraintdef(oid) from pg_constraint where conrelid = 'private.share_links'::regclass and conname like 'share_links_%check' order by 1;
-- share_links_check                 CHECK (((revoked_by IS NULL) OR (revoked_at IS NOT NULL)))                       (unchanged)
-- share_links_document_type_check   ... 'payslip'::text, 'customer_statement'::text ...                              (7 types)
-- share_links_snapshot_check        CHECK (((document_type = 'customer_statement'::text) OR (snapshot IS NULL)))
-- share_links_snapshot_whole_check  CHECK (((snapshot IS NULL) OR COALESCE((((snapshot -> 'document'::text) -> 'branch_scoped'::text) = 'false'::jsonb), false)))
-- share_links_token_check           CHECK ((token ~ '^[A-Za-z0-9_-]{43}$'::text))                                    (unchanged)
select count(*) filter (where document_type = 'customer_statement') as statement_links, count(*) filter (where snapshot is not null) as with_snapshot,
       count(*) as total from private.share_links;                  -- 0, 0, and P4's total (more only if a link was made since)

-- A5 the rate rules
select scope, key_type, max_hits, window_seconds from private.rate_limit_rules
 where scope in ('rpc:share_statement', 'rpc:alerts_counts', 'rpc:public_document_view') order by 1;
-- rpc:alerts_counts          user   30   60
-- rpc:public_document_view   token  120  60      (unchanged)
-- rpc:share_statement        user   30   600

-- A6 nothing else moved: the old links' tokens, owners and expiry are untouched (the column list is the old one plus snapshot)
select count(*) from information_schema.columns where table_schema = 'private' and table_name = 'share_links';    -- 11 (was 10)

-- A7 the anonymous reader on the same links: run the P9 query again (it picks the same oldest live link of each type) and compare.
--    EVERY column of EVERY row equal to P9's: whole_md5, rest_md5, company_md5 and buyer_md5. Nothing about an existing link changes in
--    this batch (the new public_document_view only adds the statement branch; the buyer block is byte for byte the 20270122000004 one).
--    On the local harness the six existing types (invoice, return, quote, receipt, purchase order, payslip) gave six identical rows.
--    A different whole_md5 is a stop: compare the two answers before the deploy. (The document's own status can change if someone paid
--    or cancelled it in between: that is why the window is quiet; then compare the other three columns.)

-- A8 alerts_counts exists, authenticated may call it, anon may not (it cannot be CALLED from the editor: see below)
select has_function_privilege('authenticated', 'public.alerts_counts(uuid, jsonb)', 'EXECUTE') as auth,
       has_function_privilege('anon', 'public.alerts_counts(uuid, jsonb)', 'EXECUTE') as anon;               -- t, f
```

**`alerts_counts` cannot be called from the SQL editor.** It starts with `private.authorize`, which needs a signed-in member's session
(`auth.uid()`); from the editor it answers `NOT_AUTHENTICATED` — which is itself proof that the function exists and is guarded. The owner
confirms it from the app instead (§4 step 6): the bell, and in Supabase → Logs → API (or Edge/Postgres logs) the request
`POST /rest/v1/rpc/alerts_counts` answering **200** (a **404** means file 02 is not applied or the schema cache was not reloaded:
`notify pgrst, 'reload schema';`).

Then: Supabase advisors (security, performance) on production; any new finding goes to the owner before the deploy is announced.

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

The by-hand form of the T007b scenarios (e2e `statement-share`, `alerts`, `exports`), with the owner (all branches) and, for 3 and 5, a
member limited to one branch:

1. **Customer with a debt → debts list → «ذكّر بالدين».** The WhatsApp window opens with a text that names the customer, the balance (and
   the overdue amount when there is one) and a link `…/share/<token>`. Do not paste the link anywhere public.
2. **Open that link in a private window** (no session): the customer's statement, headed with the date it was made («كما في …»), the
   company's name and identity, the lines of the last 90 days, the closing balance; no phone, no national ID, no tax number of the customer.
   Open it on a phone as well: it must be readable without zooming.
3. **Frozen.** Record a receipt for that customer, reopen the same link: **the page has not changed** (a frozen copy). Press «ذكّر بالدين»
   again: a new link with the new balance (the first stays valid until it expires in 7 days). A branch-limited member: the same button
   sends the reminder **as text, without a link**. On the customer page «أرسل الرصيد» shows the notice that no link is sent.
4. **Customer page → «أرسل الرصيد»**: the same, with the balance and the link on its own line.
5. **Wrong or old links:** `…/share/` + 43 random characters → «not found» page; no error page.
6. **The bell.** After the page is idle (a few seconds): create an item with a minimum above its stock → the bell shows 1 more; open the
   panel: «below minimum» links to the low-stock report with the same number; with an overdue customer invoice, «overdue customers» links
   to the aging report with the same number. A member without inventory rights sees no stock row at all (the key is absent, not zero).
   Switch the branch in the shell: the counts change to that branch's and the other branch's are never shown. Supabase API logs: `rpc/alerts_counts` 200.
7. **Exports:** the sales invoices list → download: the file opens in Excel with Arabic text correct, phone numbers and item codes keep their
   leading zero, amounts add up; on a list with more than the cap, the file ends with one explanatory line (not a silently cut file).
8. `audit.log` of the test company: nothing unexpected (making a share link and reading the bell write no audit entry, as before; the only new rows are rate counters and the links themselves).

## 5. Known limits and what to tell the owner before the apply

- **A statement link is a frozen copy.** It shows the account as it was the moment the link was made (the page says «كما في <date>»); a
  payment, a new invoice or a profile change afterwards does not change it. Send a new link for a new balance.
- **It expires after 7 days** (as a payslip link) and answers «not found» after that, or when revoked (`share_link_revoke` revokes every
  live statement link of the customer). The stored copy stays in `private.share_links.snapshot` after expiry (no cleanup yet).
- **Only a member who covers all branches can create one** (and needs permission to view customers): a statement link is the customer's
  WHOLE account. A branch-limited member sends the reminder or the balance as plain text, with no link. The server answers him with the
  same bare «not found» as for a customer he cannot see.
- **One link per statement:** pressing again while nothing changed returns the same live link (`created_by` names whoever made it first);
  a new movement, another day or a profile change makes a new link. At most 30 statement links per user per 10 minutes.
- **Up to 2,000 lines, 90 days:** over that cap the newest lines are dropped (a known, deferred limit of `customer_statement`; the
  snapshot's `truncated` says so). Not a concern for a normal customer in 90 days.
- **A company's own reminder text saved before this batch still says «تفاصيل الفاتورة»** (it was written around an invoice link), while its
  `{link}` now opens the customer's statement. The company can edit its text in the settings. The app's own default text is already worded for the statement.
- **`{overdue}`** (the overdue amount) cannot be saved in a company's reminder text yet: the settings do not accept it. The app's default
  text uses it; a company text can only use `{customer_name}`, `{number}`, `{total}` and `{link}`.
- **The bell's stock counts stop at «1000+»** (a count of 1000 means 1000 or more) so no page counts a huge catalog to the end; the two
  overdue counts are exact. The bell hides every count on a failed read and never shows another user's or another branch's.
- **Exports are CSV that Excel opens** (UTF-8 with a mark, not `.xlsx`); an export that reaches the 10,000-row cap ends with a visible
  notice to narrow the filter. See `docs/exports.md`.
- **Nothing changes for links already sent.** Invoice, return, quote, receipt, order and payslip links answer byte for byte as before (A7).
- **No rollback by migration.** No file has a down migration (`docs/ops/rollback.md`):
  - a file that is refused or fails leaves nothing of itself; production stays at the previous file and the old app keeps working on it.
    Do not deploy the new app until both files are in (§0 step 4);
  - **after the apply, the app can be rolled back in Vercel** (`rollback.md` §1) to main `d708875`: the old app works on the new database
    for everything it knows. **One thing does not survive a rollback: a statement link already sent.** The database still answers the link
    (type `customer_statement`, key `document` without `date`), but the public page of `d708875` (`src/app/share/[token]/page.tsx` →
    `SharedDocumentView`) knows no such type: it falls through to the invoice layout and calls `date(d.date)` on a missing `date`, which
    throws while rendering, so **the customer sees the app's generic error page, not the statement** (read from the code of that commit; not
    run). No data leaks and nothing is lost; the same link opens again when the app is rolled forward, if it has not expired (7 days).
    So after a rollback, tell the owner not to send statements, and warn customers who ask. The bell disappears with the old build;
    `alerts_counts` and its rate rule stay in the database unused;
  - **the T007a warning about tills does not apply to this rollback.** T007a's old build refused invoices carrying the new till's
    `printedSeller` key; `d708875` is the build that has it, and this batch changes nothing under `src/pos` or `src/lib/pos` (checked:
    `git diff d708875..HEAD -- src/pos src/lib/pos` is empty), so a till's un-uploaded sales upload normally on either build. (Rolling back
    to a build older than T007a would bring the T007a warning back: `docs/ops/apply-t007a-migrations.md` §5.)
  - a wrong migration is answered by a new, reviewed migration (`rollback.md` §3). Do not drop `snapshot` by hand: a frozen statement
    cannot be rebuilt as it was. A restore (`rollback.md` §4) is for a disaster only.
- The apply files hold the migrations' text in full: they are built for this commit only. A migration changed after the files were built
  is refused by its own md5 guard; build the files again (§2 step 1).
