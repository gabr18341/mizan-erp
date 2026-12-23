# Applying the T004 follow-up migrations to production (batch 3)

Owner/controller runbook for the T004 follow-up round (branch `feat/t004-followups`). Nothing here is run by CI. Every check below is
read-only; the apply itself is the staging method of `docs/ops/apply-t004-migrations.md` §2 (the CLI's `db push` is not used).

| batch | files | production before | production after |
|---|---|---|---|
| 3 | `20270113000016` … `20270113000023` (8 files, 47 parts at the default limit) | `20270113000015` | `20270113000023` |

The files, in the order they are applied (parts and `enc_md5` from `stage-migrations.py` at the commit the runbook was written; **re-run it at
the commit you apply and compare**, §2):

| # | file | parts | enc_md5 | what it does |
|---|---|---|---|---|
| 16 | `20270113000016_pos_sync_issues_done_idx.sql` | 1 | `fe779f7e04a9819cd64c98210133724b` | two partial indexes for the closed («منتهية») tab of the POS review |
| 17 | `20270113000017_sales_draft_creator_check.sql` | 6 | `8ce01f145136c88a67b28d0d2c7da875` | `sales_invoice_save_draft`: only the creator, or `sales.invoice.cancel` at the branch, replaces a draft (`DRAFT_NOT_OWN`) |
| 18 | `20270113000018_sales_ar_aging_perf.sql` | 8 | `9a0711478d53a0ec243297c298e707b9` | AR aging statement without nested loops; `report_ar_aging` filter `totals_only`; the dashboard uses it |
| 19 | `20270113000019_sales_payment_attachments_branch_scope.sql` | 1 | `413148c8050d47d724299260b18c1613` | receipt images readable by branch (select policy), two partial indexes |
| 20 | `20270113000020_platform_company_logo.sql` | 5 | `e2b5d3a6e72c2d744b19c5cb54659423` | private bucket `company-logos`, its two policies, `logo_path` rules in `company_update_settings`, logo in `pos_common_json` |
| 21 | `20270113000021_sales_quote_share_links.sql` | 4 | `a3ad290701311b3a557fbef92725c278` | quote share links; `register_share_token` refuses unknown types |
| 22 | `20270113000022_inv_engine_cover_records.sql` | 7 | `2d1cf321b01f2ced1871f28e0adfc771` | `neg_qty`, `covered_qty`, `reverses_move_id` on `stock_move_costs`; engine records them |
| 23 | `20270113000023_sales_return_exact_cover.sql` | 15 | `9e001b1dce58ae41f985f3227e7eb294` | `sales_return_post`: exact replay of the return cost (N-4) |

The round creates **no table and no function** (only `create or replace` of existing functions, same signatures, grants kept), so
`scripts/rpc-signatures.json` is unchanged.

## 0. Order, and when

1. CI fully green on the final commit of the PR (db, db-upgrade, types-drift, e2e, bundle-size). Two things only CI can prove, say so before
   applying: the AR aging speed on PostgreSQL 17 (the local harness is PG16; the CI db job runs the perf test), and the real Storage API with
   the new select policy (the harness has a storage shim; only the e2e test "upload a Bankak image, post, open it from the invoice" uploads
   with `upsert:false` and opens a signed URL for real).
2. Apply the migrations **in order, one execution per file** (§2), with the checks of §1 before and §3 after. **Apply before merge (B1).**
3. Merge the PR only on green CI (B2) and only after the last file is applied. The merge triggers the Vercel deploy; the new app calls
   `totals_only`, the quote share type and the `company-logos` bucket, which exist only after the apply.

Run in a quiet hour (§1 P5 gives the expected lock time for file 22). Every block sets `set local lock_timeout = '5s'`: a block that meets a
long transaction stops, nothing of that file stays, and the same block is run again. `lock_timeout` limits the **wait** for a lock, not how
long the statement then holds it. Take a dump of `public`, `audit` and `private` (`supabase db dump --data-only`, read-only) first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger: production is at the batch-2 head and nothing is newer
select max(version) from supabase_migrations.schema_migrations;                                   -- = '20270113000015'
select version from supabase_migrations.schema_migrations where version > '20270113000015';      -- 0 rows

-- P2 no name collisions (indexes, columns, policies, bucket, constraint)
select indexname from pg_indexes where schemaname = 'public' and indexname in
  ('sync_issues_done_idx', 'sync_issues_done_branch_idx', 'document_payments_attachment_idx', 'vouchers_attachment_idx',
   'stock_move_costs_reverses_idx');                                                                -- 0 rows
select column_name from information_schema.columns where table_schema = 'public' and table_name = 'stock_move_costs'
   and column_name in ('neg_qty', 'covered_qty', 'reverses_move_id');                               -- 0 rows
select policyname from pg_policies where schemaname = 'storage' and tablename = 'objects'
   and policyname in ('company_logos_insert', 'company_logos_select');                              -- 0 rows
select policyname, cmd from pg_policies where schemaname = 'storage' and tablename = 'objects'
   and policyname like 'payment_attachments%';                                                      -- insert + select (000019 replaces the select)
select id from storage.buckets where id = 'company-logos';                                          -- 0 rows
select conname, pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'private.share_links'::regclass and conname = 'share_links_document_type_check';
                                                                  -- ONE row with exactly 3 types: sales_invoice, sales_return, customer_receipt

-- P3 no new function names, no overloads of the ones redefined (one row per name; 000016-000023 create no function)
select p.pronamespace::regnamespace, p.proname, count(*) from pg_proc p
 where p.proname in ('sales_invoice_save_draft', 'customer_open_items', 'report_ar_aging', 'report_owner_dashboard', 'share_check_args',
   'share_doc_visible', 'register_share_token', 'public_document_view', 'company_update_settings', 'pos_common_json', 'apply_stock_move',
   'sales_return_post') group by 1, 2 having count(*) > 1;                                          -- 0 rows

-- P4 who runs the blocks, and that it may create the bucket and the storage policies
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');   -- postgres, false, 17.x
select has_table_privilege('storage.buckets', 'INSERT');                                           -- true (000020 inserts the bucket itself)
select exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'payment_attachments_insert');  -- true

-- P5 row counts for the locks of file 22 (and the sizes of the other tables the round indexes)
select c.relname, c.reltuples::bigint as est_rows, pg_size_pretty(pg_total_relation_size(c.oid)) as total_size
  from pg_class c where c.oid in ('public.stock_move_costs'::regclass, 'public.stock_moves'::regclass, 'public.document_payments'::regclass,
                                   'public.vouchers'::regclass, 'public.sync_issues'::regclass, 'private.share_links'::regclass);
select count(*) as stock_move_costs_rows from public.stock_move_costs;                              -- exact count; one sequential scan, read-only
-- Stale data the migrations would trip over (informational, expected 0 / small)
select count(*) from public.companies where settings ? 'logo_path';                                  -- stray settings.logo_path copies 000020 removes (audited)

-- P6 anon baseline (compare after)
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = only public_document_view

-- P7 RLS forced on every public table now (the round adds none; same answer after)
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- save the list

-- P8 nothing long-running that the locks would wait on
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows
```

**Lock time of file 22 (apply in a quiet hour).** `20270113000022` does three things under table locks on `public.stock_move_costs`, and
`apply_stock_move` (every sale, purchase, transfer, count and cancel) writes to that table, so they wait while it runs:

1. `alter table ... add column neg_qty, covered_qty, reverses_move_id` (nullable, no default: no rewrite) with two `check` constraints:
   `ACCESS EXCLUSIVE` on `stock_move_costs`.
2. `add foreign key (company_id, reverses_move_id) references stock_moves`: the same statement validates the key with one sequential scan of
   `stock_move_costs` (all new values are null, so nothing is probed in `stock_moves`), taking `SHARE ROW EXCLUSIVE` on `stock_moves` too.
3. `create index stock_move_costs_reverses_idx` **without `concurrently`**: `SHARE` on `stock_move_costs`, which blocks writes (reads continue)
   until the index is built.

Estimate for production from P5: the table is read about three times (constraint scan, key scan, index build). On a table of a few hundred
thousand narrow rows that is **a second or two in total**; at one million rows expect **several seconds**; at ten million rows **tens of
seconds** with sales and receipts waiting. The first time is a rule of thumb, **not measured on production**; use the exact count from P5 and the
size: if `stock_move_costs` is under about 1 GB, apply at once in a quiet hour; above that, stop and ask first (the alternative is an
owner-approved edit to build the index `concurrently` outside the block, which this runbook does not do). Writers that wait longer than the app's
timeouts fail and retry; none loses data. Files 16 and 19 also create non-concurrent partial indexes (`sync_issues`, `document_payments`,
`vouchers`); those tables are small next to the stock tables and the partial predicates keep the indexes small.

## 2. The apply (staging method)

Same transport as `docs/ops/apply-t004-migrations.md` §2: staging schema, encoded parts, one `do $mzapply$` block per file.

1. Staging table (inert, no grants to the API roles; skip if it exists from the earlier batch and is empty or dropped):
   ```sql
   drop schema if exists mizan_stage cascade;
   create schema mizan_stage;
   revoke all on schema mizan_stage from public, anon, authenticated;
   create table mizan_stage.chunks (file text not null, part int not null, body text not null, primary key (file, part));
   ```
2. Generate the parts and blocks on a machine with the repo, at the commit being applied. The glob must pick exactly the 8 files:
   ```
   python3 scripts/ops/stage-migrations.py --glob 'supabase/migrations/202701130000[12][0-9]*.sql' --prev 20270113000015 --out /tmp/stage-t004f
   ```
   **That pattern also matches 10..15.** To stage only 16..23 either run it in a scratch directory that holds a copy of just those 8 files
   (as this runbook was written), or pass a glob that selects them (shell braces are not expanded inside quotes). Check the output: 8 lines,
   `total parts 47`. Then `python3 scripts/ops/stage-migrations.py --self-check`. The script keeps `revoke`/`grant` apart from DML and row locks
   (the cancellation of 2027-01-13, batch 2), so the default limit works.
3. Insert every part (`insert.<version>.<NNN>.sql`) into `mizan_stage.chunks`; compare the returned md5 and length with `manifest.json`
   `part_md5` / `part_len`; a part that differs is inserted again.
4. Run `verify.sql`: one row per file, `parts` and `enc_md5` must equal the table at the top of this runbook and `manifest.json`:
   ```sql
   select file, count(*) as parts, md5(string_agg(body, '' order by part)) as enc_md5
     from mizan_stage.chunks group by file order by file;        -- 8 rows
   ```
5. Run each `block.<version>.sql` **in order, each as its own execution**. A block checks the md5 of the restored text and that production is at
   the expected previous version, executes the file and records the version. If block N fails, stop: production stays at N-1; fix what the
   message names (re-stage the file if the md5 failed) and run block N again.
6. Verify (§3). If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).
7. Merge the PR (only on green CI), smoke-test, then the owner drops the staging schema (§5).

### Storage buckets

- **`company-logos` is created by migration 20270113000020** (`insert into storage.buckets ... on conflict (id) do nothing`). The owner does
  **not** create it in the dashboard. Settings written by the migration: `public = false`, `file_size_limit = 204800` (200 KB),
  `allowed_mime_types = {image/png, image/jpeg, image/webp}`. No SVG (the receipt is printed in an iframe that must never run a script).
  Policies on `storage.objects`: `company_logos_insert` (path `<company_id>/logo/<uuid>.(png|jpg|webp)` and `settings.manage` in that company) and
  `company_logos_select` (any active member of the company). **Append-only**: no update or delete policy, each upload takes a new name, a replaced
  or removed logo's object stays as an orphan. If someone created a bucket of that name by hand first, the `on conflict do nothing` keeps the
  hand-made settings: P2 requires 0 rows, so this cannot happen silently.
- **`payment-attachments` already exists** (created by `20270112000007`); 000019 changes only its select policy (§3 A4). No dashboard step.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select version from supabase_migrations.schema_migrations where version > '20270113000015' order by 1;   -- 8 rows, 000016..000023

-- A2 new indexes and columns
select indexname from pg_indexes where schemaname = 'public' and indexname in
  ('sync_issues_done_idx', 'sync_issues_done_branch_idx', 'document_payments_attachment_idx', 'vouchers_attachment_idx',
   'stock_move_costs_reverses_idx') order by 1;                                                     -- 5 rows
select column_name, data_type from information_schema.columns where table_schema = 'public' and table_name = 'stock_move_costs'
   and column_name in ('neg_qty', 'covered_qty', 'reverses_move_id') order by 1;                    -- 3 rows (numeric, numeric, uuid)
select conname, pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'public.stock_move_costs'::regclass and contype = 'f' and pg_get_constraintdef(oid) like '%reverses_move_id%';   -- 1 row
select count(*) from public.stock_move_costs where neg_qty is not null or covered_qty is not null or reverses_move_id is not null;  -- 0 (no backfill, by decision)

-- A3 the share constraint has 4 types
select pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'private.share_links'::regclass and conname = 'share_links_document_type_check';
                                                  -- sales_invoice, sales_return, customer_receipt, sales_quote (exactly 4)

-- A4 storage: bucket, limits, policies
select id, public, file_size_limit, allowed_mime_types from storage.buckets where id in ('company-logos', 'payment-attachments') order by 1;
                                       -- company-logos: false, 204800, {image/png,image/jpeg,image/webp}; payment-attachments: false, 5242880
select policyname, cmd, roles from pg_policies where schemaname = 'storage' and tablename = 'objects'
   and (policyname like 'company_logos%' or policyname like 'payment_attachments%') order by 1;
       -- company_logos_insert (INSERT), company_logos_select (SELECT), payment_attachments_insert, payment_attachments_select; all {authenticated}
       -- no UPDATE or DELETE policy for either bucket
select policyname from pg_policies where schemaname = 'storage' and tablename = 'objects' and cmd in ('UPDATE', 'DELETE')
   and (policyname like 'company_logos%' or policyname like 'payment_attachments%');                 -- 0 rows
select pg_get_expr(polqual, polrelid) like '%document_payments%' as select_is_branch_scoped
  from pg_policy where polname = 'payment_attachments_select' and polrelid = 'storage.objects'::regclass;     -- true

-- A5 functions: anon unchanged; one row per name; definer + search_path kept
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = P6: only public_document_view
select p.pronamespace::regnamespace, p.proname, pg_get_function_identity_arguments(p.oid) args, p.prosecdef, p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') auth, has_function_privilege('anon', p.oid, 'EXECUTE') anon
  from pg_proc p
 where p.proname in ('sales_invoice_save_draft', 'customer_open_items', 'report_ar_aging', 'report_owner_dashboard', 'share_check_args',
   'share_doc_visible', 'register_share_token', 'public_document_view', 'company_update_settings', 'pos_common_json', 'apply_stock_move',
   'sales_return_post') order by 1, 2;
-- one row per name; prosecdef t (share_check_args is not definer, immutable); proconfig has search_path= (report_ar_aging also statement_timeout=15s);
-- public ones: auth t / anon f, except public_document_view (auth f, anon t); private ones: auth f / anon f
select p.proname from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.prosecdef
   and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%');               -- 0 rows

-- A6 RLS forced: the round creates no table; the list equals P7 (no new row)
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- = P7
select has_table_privilege('anon', 'private.share_links', 'SELECT'), has_table_privilege('authenticated', 'private.share_links', 'SELECT');   -- f, f

-- A7 logo backfill (000020)
select count(*) from public.companies where settings ? 'logo_path';                                  -- 0

-- A8 timing of the aging and the dashboard (read-only, as postgres in the SQL editor; PG17 is where this was never measured)
--   explain (analyze, buffers) select count(*) from private.customer_open_items('<company uuid>', null, null);
--   Reference on the local harness (PG16): 4,000 customers / 160,000 customer lines about 0.9 s. Over 5 s: run `analyze` on journal_entries,
--   journal_lines, sales_invoices, vouchers and voucher_allocations, time again, and report it before anything else. Then open the owner
--   dashboard and «أعمار الذمم» in the app: both far below the 15 s statement timeout.
```

Smoke test as owner (before telling anyone the batch is live):
- home dashboard (receivables block shows);
- save a sale draft, then as a second member without `sales.invoice.cancel` try to replace it: the message is the DRAFT_NOT_OWN one;
- upload a Bankak image on a sale, post it, open it from the invoice, and open it as a member of another branch (must not open);
- `settings/company`: upload a PNG logo under 200 KB, then a 300 KB file (refused), then remove it; print a POS receipt;
- create a quote, share it on WhatsApp, open the link in a private window, revoke it;
- a return of a sale; `public.sync_issues`, the closed tab of the POS review, and `audit.log` for unexpected rows.

## 4. Known limits (state them to the owner before the apply)

- **N-4 is not fully closed.** The return cost replay is exact only where the engine can link the reversing inbound move to the outbound it
  reverses. Two rare paths are **not linked** and still behave as before, so a return of a sale made below zero can still book a wrong cost
  through them: **reversing a write-off** (its moves carry `stock_adjustment_reversal` and the reversal document's own ids) and **cancelling a
  transfer that was already sent** (`stock_transfer_cancel`). Only a sale made while the company quantity of the item is negative, followed by
  one of these reversals, then the receipt that refills the sale's deficit, and then a return of that sale, reaches it (TRD 03, N-4 note).
- **Moves posted before 20270113000022 keep the old behaviour**: no backfill (`stock_move_costs` is immutable by trigger), so the three new
  columns are null for them and a null link is not a reversal.
- **No logo on the public share page** (`/share/[token]`; since 2026-12-23 the office A4 print has its own page inside the app, with the logo): the page has no session and a private bucket cannot be read
  without the service role; a public bucket would put the company id in a URL. `public_document_view` is unchanged.
- **The POS A4 renderer (`src/pos/print/a4.ts`) has no caller yet**: the logo reaches the 58 and 80 mm receipts only.
- **Logo files are never deleted**: replaced or removed logos stay in `company-logos` as orphans (append-only, no delete policy).
- **Unsaved receipt images are unreadable through the API** after 000019: an image is readable once a payment, voucher or draft invoice the
  caller may read names it. The upload itself (`upsert:false`) is unchanged.
- **Two things were proved only in CI, not on PostgreSQL 17 or the real Storage API**: the AR aging speed (the CI db job has the perf test),
  and the image upload and open path (the CI e2e).

## 5. Cleanup the owner still has to do

Drop the staging schema in the Supabase SQL editor (the SQL tool's confirmation layer refuses it from the agent):

```sql
drop schema mizan_stage cascade;
```
