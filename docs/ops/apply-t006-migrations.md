# Applying the T006 migrations to production (batch 5)

Owner/controller runbook for branch `t006/integration` (the "important missing fields" task: tax kind, purchase due date, company,
employee, customer and supplier identity, the party as issued on documents). Nothing here is run by CI. Every check is read-only; the
apply itself is the staging method of `docs/ops/apply-t004-migrations.md` §2 (the CLI's `db push` is not used). The full release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`, which was written for T005. For this batch read it as follows:

- **Applies:** A1; A3–A5 with this runbook's §1 (P1–P9) in place of apply-t005's; C1–C3 with **these 7 files** and this runbook's §2 and
  §3; D1–D2 (merge only after file 07 is applied); F (add: a customer and a supplier with a tax number and commercial registration, a
  sale and a purchase invoice for them, the print and the share link show the numbers as issued); G.
- **Does not apply:** A2 (perf run: optional here, no hot path changed), B (settings already done), D0 and E (TOTP and the first admin
  sign-in were T005's), and the "file 13" remark in D1.

| batch | files | production before | production after |
|---|---|---|---|
| 5 | `20270121000001` … `20270121000007` (7 files, 87 parts at the default limit) | `20270120000014` | `20270121000007` |

The files, in the order they are applied. Parts and `enc_md5` come from `stage-migrations.py` with `--prev 20270120000014` (production's
head: T005 applied 2026-12-17) at the T006 final fix commit (files 04, 05 and 06 changed last there: the warning codes); **re-run it at the
commit you apply and compare** (§2). A file whose `enc_md5` differs from this table was changed after the runbook was written: stop and ask.

| # | file | parts | enc_md5 | what it does |
|---|---|---|---|---|
| 01 | `20270121000001_acc_tax_kind.sql` | 5 | `1785974951ebf12c483db381a5b3653e` | `taxes.kind` (standard / zero / exempt) and its two checks; `tax_upsert`, `report_tax` (supplies split) |
| 02 | `20270121000002_pur_invoice_due_date.sql` | 18 | `9ff9bf6274848a8f6fc2d6b453aa4155` | `purchase_invoices.due_date`; **backfill M2-DUE** (posted invoices: date + the supplier's terms); save, post, AP aging |
| 03 | `20270121000003_platform_company_identity.sql` | 8 | `3a3fe95883930c4f91f55722d446236b` | nine identity columns on `companies` (no backfill); new RPC `company_profile_update`; share page and POS read them |
| 04 | `20270121000004_hr_employee_identity.sql` | 17 | `d4b51b5961afbf07452612abbfdf5a87` | new table `employee_identity` (forced RLS); new RPC `employee_identity_set`; employee import columns (`ID_EXPIRED` warnings) |
| 05 | `20270121000005_sales_customer_identity.sql` | 16 | `0c050dd73fa80b41b0e6277200ed5440` | six columns on `customers`; **backfill M5-TYPE (rewrites every customer row)**; `national_id` withheld by a column grant; new RPC `customer_national_id` |
| 06 | `20270121000006_pur_supplier_identity.sql` | 15 | `817af2c65eeb46d4e9b65f3ddc0f5097` | four columns on `suppliers`; new table `supplier_bank` (forced RLS, narrowest readers); supplier upsert and import |
| 07 | `20270121000007_party_snapshot.sql` | 8 | `4be87e97fdb53e9ae2d93246ac0e7313` | `party_snapshot` on 7 document tables, trigger `party_snapshot`; **backfill M7-SNAP under `ACCESS EXCLUSIVE` on the 7 tables** |

The batch adds **3 public RPCs** (`scripts/rpc-signatures.json`: 184 → 187: `company_profile_update`, `employee_identity_set`,
`customer_national_id`; `docs/trd/03-rpc-catalog.md`), 2 tables (`employee_identity`, `supplier_bank`), 28 columns on existing tables and
no storage bucket. No existing signature changes. Duplicate-number and expiry warnings follow one convention (final fix round):
UPPER_SNAKE codes naming the field (`TAX_NUMBER_IN_USE`, `COMMERCIAL_REGISTRATION_IN_USE`, `ID_EXPIRED`) and, for customers and suppliers
alike, the holder as `party_id`, `party_code`, `party_name`, `count` (an earlier row of an import file: `first_row`).

## 0. Order, and when

1. CI fully green on the final commit (db, db-upgrade — it re-runs the three backfills and requires `UPDATE 0` — types-drift, e2e,
   bundle-size).
2. Apply the files **in order, one execution per file** (§2), with §1 before and §3 after.
3. **Apply all 7 migrations before the Vercel deploy.** The new pages read the new columns (`taxes.kind`, `purchase_invoices.due_date`,
   the company, customer and supplier identity, `party_snapshot`) and call the three new RPCs: the new app on a database without them
   fails on those pages. The other way round is safe: the old app keeps working on any prefix of the batch (every change is additive; the
   old app reads `customers` by named columns, so file 05's column grant does not touch it; an old till ignores the new keys of
   `pos_bootstrap` / `pos_delta`). Merge and deploy right after file 07 and §3.
4. Supabase advisors (security and performance) on production after the apply (controller), and the smoke test of `production-deploy.md`.

**Quiet window.** Production today is tiny (read-only count of 2026-12-19: 1 company, 4 customers, 1 supplier, 14 posted sales invoices,
1 purchase invoice, 2 vouchers, 1 quote, 0 purchase orders): every block holds its locks for milliseconds. Still apply in a short quiet
window — about 15 minutes, no sale being made at the counter or in the back office: P8 just before file 01, the seven blocks back to back,
§3, then the deploy. Every file sets `set local lock_timeout = '5s'`: a block that meets a long transaction stops, nothing of that file
stays, and the same block is run again. Take a dump first (`docs/ops/backup-restore.md` §1).

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger: production is at the batch-4 head and nothing is newer
select max(version) from supabase_migrations.schema_migrations;                                   -- = '20270120000014'
select version from supabase_migrations.schema_migrations where version > '20270120000014';      -- 0 rows

-- P2 no name collisions: the tables, columns and indexes the batch creates
select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where (n.nspname, c.relname) in (('public','employee_identity'), ('public','supplier_bank'), ('public','employee_identity_id_number_uq'),
   ('public','employee_identity_si_uq'), ('public','customers_tax_number_key_idx'), ('public','customers_commercial_registration_key_idx'),
   ('public','suppliers_tax_number_key_idx'), ('public','suppliers_commercial_registration_key_idx'), ('public','supplier_bank_changed_idx'));
                                                                                                    -- 0 rows
select table_name, column_name from information_schema.columns
 where table_schema = 'public' and (table_name, column_name) in (('taxes','kind'), ('purchase_invoices','due_date'),
   ('companies','legal_name'), ('companies','name_en'), ('companies','tax_number'), ('companies','commercial_registration'),
   ('companies','address'), ('companies','city'), ('companies','country'), ('companies','phone'), ('companies','email'),
   ('customers','customer_type'), ('customers','tax_number'), ('customers','commercial_registration'), ('customers','national_id'),
   ('customers','contact_name'), ('customers','email'), ('suppliers','tax_number'), ('suppliers','commercial_registration'),
   ('suppliers','contact_name'), ('suppliers','email'), ('sales_invoices','party_snapshot'), ('sales_returns','party_snapshot'),
   ('sales_quotes','party_snapshot'), ('purchase_invoices','party_snapshot'), ('purchase_returns','party_snapshot'),
   ('purchase_orders','party_snapshot'), ('vouchers','party_snapshot'));                            -- 0 rows

-- P3 the size of each backfill (save the numbers: §3 A6 compares with them)
select 'M2-DUE purchase_invoices' as backfill, count(*) from public.purchase_invoices i join public.suppliers s
    on s.company_id = i.company_id and s.id = i.supplier_id
 where i.number is not null and s.payment_terms_days is not null
union all select 'M5-TYPE customers', count(*) from public.customers
union all select 'M7 sales_invoices', count(*) from public.sales_invoices where posted_at is not null
union all select 'M7 sales_returns', count(*) from public.sales_returns
union all select 'M7 sales_quotes', count(*) from public.sales_quotes where status <> 'draft'
union all select 'M7 purchase_invoices', count(*) from public.purchase_invoices where posted_at is not null
union all select 'M7 purchase_returns', count(*) from public.purchase_returns
union all select 'M7 purchase_orders', count(*) from public.purchase_orders where status not in ('draft', 'cancelled')
union all select 'M7 vouchers', count(*) from public.vouchers v where v.posted_at is not null and v.party_type in ('customer', 'supplier')
   and (exists (select 1 from public.customers c where v.party_type = 'customer' and c.company_id = v.company_id and c.id = v.party_id)
        or exists (select 1 from public.suppliers s where v.party_type = 'supplier' and s.company_id = v.company_id and s.id = v.party_id));
-- Today: M5-TYPE 4, M7 sales_invoices 14, the rest 0..2. A total of several hundred thousand: stop and read the lock note below.

-- P4 no overloads now, and none of the 20 new function names exists yet
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows
select p.pronamespace::regnamespace, p.proname from pg_proc p
 where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.proname in (
   'company_profile_update', 'employee_identity_set', 'customer_national_id',
   'identity_code', 'identity_import_day', 'employee_identity_errors', 'identity_doc_key', 'employee_identity_dup',
   'customer_default_type', 'customer_number_text', 'customer_identity_key', 'customer_visible', 'customer_identity_dup',
   'iban_valid', 'supplier_bank_stamp', 'supplier_ident_key', 'supplier_identity_value',
   'customer_party_snapshot', 'supplier_party_snapshot', 'party_snapshot_stamp');                  -- 0 rows

-- P5 row counts and sizes for the lock estimate below
select c.relname, c.reltuples::bigint as est_rows, pg_size_pretty(pg_total_relation_size(c.oid)) as total_size
  from pg_class c where c.oid in ('public.customers'::regclass, 'public.suppliers'::regclass, 'public.companies'::regclass,
   'public.taxes'::regclass, 'public.sales_invoices'::regclass, 'public.sales_returns'::regclass, 'public.sales_quotes'::regclass,
   'public.purchase_invoices'::regclass, 'public.purchase_returns'::regclass, 'public.purchase_orders'::regclass, 'public.vouchers'::regclass);

-- P6 baselines to compare after: anon may execute only public_document_view; RLS forced on every public table; customers is read
--    with a table-level SELECT today (file 05 replaces it with column grants)
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- only public_document_view
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- save
select has_table_privilege('authenticated', 'public.customers', 'SELECT');                          -- true

-- P7 no trigger is disabled today on the tables whose triggers files 02, 05 and 07 switch off around their backfills
select tgrelid::regclass, tgname from pg_trigger
 where not tgisinternal and tgenabled = 'D' and tgrelid in ('public.customers'::regclass, 'public.sales_invoices'::regclass,
   'public.sales_returns'::regclass, 'public.sales_quotes'::regclass, 'public.purchase_invoices'::regclass,
   'public.purchase_returns'::regclass, 'public.purchase_orders'::regclass, 'public.vouchers'::regclass);   -- 0 rows

-- P8 nothing long-running that the locks would wait on (run it again just before file 01)
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows

-- P9 who runs the blocks
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');   -- postgres, false, 17.x
```

**Lock time (P5).** Files 01, 03, 04 and 06 add nullable columns, new tables or replace functions: milliseconds. Three files write
existing rows, and each holds its table locks until its block commits:

| file | statement | lock | cost |
|---|---|---|---|
| 02 | `purchase_invoices add column due_date`, backfill M2-DUE (one UPDATE), `add constraint purchase_invoices_due_date_check` | `ACCESS EXCLUSIVE` on `purchase_invoices` | one UPDATE of the posted invoices of suppliers with terms, one scan for the check |
| 05 | `customers add column customer_type`, backfill M5-TYPE (**every customer row is rewritten**: one new row version each), `set not null`, five columns with checks, two `create index` | `ACCESS EXCLUSIVE` on `customers` (read by every sale, the POS and the sale form) | today 4 rows; about 4 s per hundred thousand customers (local harness, 2026-12-19) |
| 07 | `add column party_snapshot` + check on 7 tables, the triggers off, backfill M7-SNAP (seven UPDATEs), the triggers on | `ACCESS EXCLUSIVE` on `sales_invoices`, `sales_returns`, `sales_quotes`, `purchase_invoices`, `purchase_returns`, `purchase_orders`, `vouchers` **for the whole backfill** | about 0.1 ms per posted sales invoice (the other tables are smaller); today about 2 ms |
| 03 | nine `companies add column ... check (...)` | `ACCESS EXCLUSIVE` on `companies` | one row per company; but every request reads `companies`, so a long transaction (P8) would make it wait up to 5 s |

Rule of thumb for later, larger runs (not measured on production): at 100,000 posted sales invoices file 07 holds the seven document
tables for about 10 s, with sales, POS uploads, receipts and purchases waiting; at a million, about two minutes — stop and ask (split the
backfill) before applying a file like 07 at that size. A writer that waits longer than the app's timeout fails and retries; none loses
data. The till keeps selling offline.

## 2. The apply (staging method)

Same transport as `docs/ops/apply-t004-migrations.md` §2 (staging schema `mizan_stage`, encoded parts, one `do $mzapply$` block per file).

1. Staging table: `drop schema if exists mizan_stage cascade; create schema mizan_stage; revoke all on schema mizan_stage from public, anon,
   authenticated; create table mizan_stage.chunks (file text not null, part int not null, body text not null, primary key (file, part));`
2. Generate the parts on a machine with the repo, at the commit being applied, from a scratch directory that holds **only the 7 files**:
   ```
   mkdir -p /tmp/t006mig && cp supabase/migrations/2027012100000[1-7]*.sql /tmp/t006mig/
   python3 scripts/ops/stage-migrations.py --glob '/tmp/t006mig/*.sql' --prev 20270120000014 --out /tmp/stage-t006
   python3 scripts/ops/stage-migrations.py --self-check
   ```
   Expect 7 lines and `total parts 87`; each `enc_md5` equal to the table above.
3. Insert every part (`insert.<version>.<NNN>.sql`); compare the returned md5 and length with `manifest.json` `part_md5` / `part_len`; insert a
   differing part again. Never leave the raw migration text next to the insert files for a copying agent (the incident lesson): give it the
   insert files only, and use a capable model.
4. `verify.sql`: 7 rows, `parts` and `enc_md5` equal to the table above.
5. Run each `block.<version>.sql` **in order, each as its own execution**. If block N fails, stop: production stays at N-1. Fix what the
   message names (re-stage the file if the md5 failed; `lock_timeout`: P8, then the same block again) and run block N again.
6. §3. If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 3. After the apply (read-only)

```sql
-- A1 ledger (Supabase list_migrations shows 20270121000007 last)
select version from supabase_migrations.schema_migrations where version > '20270120000014' order by 1;   -- 7 rows, 000001..000007
select max(version) from supabase_migrations.schema_migrations;                                    -- = '20270121000007'

-- A2 the new tables exist with RLS forced (no new row in the P6 list), readable only through their policies, never by anon
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- = P6
select count(*) from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r'
   and relname in ('employee_identity', 'supplier_bank');                                          -- 2
select has_table_privilege('anon', 'public.employee_identity', 'SELECT'), has_table_privilege('anon', 'public.supplier_bank', 'SELECT'),
       has_table_privilege('authenticated', 'public.supplier_bank', 'INSERT');                     -- f, f, f

-- A3 functions: 3 new public names, one row each, definer with search_path; authenticated yes / anon no
select p.proname, p.prosecdef, has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth, has_function_privilege('anon', p.oid, 'EXECUTE') as anon
  from pg_proc p where p.pronamespace = 'public'::regnamespace
   and p.proname in ('company_profile_update', 'employee_identity_set', 'customer_national_id') order by 1;
                                                                   -- 3 rows: t, t, f
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows
select p.proname from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.prosecdef
   and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%');               -- 0 rows
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = P6: only public_document_view

-- A4 columns and indexes
select count(*) from information_schema.columns
 where table_schema = 'public' and (table_name, column_name) in (('taxes','kind'), ('purchase_invoices','due_date'),
   ('companies','legal_name'), ('companies','name_en'), ('companies','tax_number'), ('companies','commercial_registration'),
   ('companies','address'), ('companies','city'), ('companies','country'), ('companies','phone'), ('companies','email'),
   ('customers','customer_type'), ('customers','tax_number'), ('customers','commercial_registration'), ('customers','national_id'),
   ('customers','contact_name'), ('customers','email'), ('suppliers','tax_number'), ('suppliers','commercial_registration'),
   ('suppliers','contact_name'), ('suppliers','email'), ('sales_invoices','party_snapshot'), ('sales_returns','party_snapshot'),
   ('sales_quotes','party_snapshot'), ('purchase_invoices','party_snapshot'), ('purchase_returns','party_snapshot'),
   ('purchase_orders','party_snapshot'), ('vouchers','party_snapshot'));                            -- 28
select count(*) from pg_indexes where schemaname = 'public' and indexname in ('employee_identity_id_number_uq', 'employee_identity_si_uq',
   'customers_tax_number_key_idx', 'customers_commercial_registration_key_idx', 'suppliers_tax_number_key_idx',
   'suppliers_commercial_registration_key_idx', 'supplier_bank_changed_idx');                      -- 7

-- A5 the customer's national ID is withheld from the table read (file 05 H): column grants, every column but national_id
select has_table_privilege('authenticated', 'public.customers', 'SELECT'),
       has_column_privilege('authenticated', 'public.customers', 'national_id', 'SELECT'),
       has_column_privilege('authenticated', 'public.customers', 'name', 'SELECT'),
       has_column_privilege('authenticated', 'public.customers', 'customer_type', 'SELECT');      -- f, f, t, t

-- A6 the backfills: nothing left for a second run (CI's db-upgrade proved the second run is UPDATE 0; these are the same WHERE clauses,
--    read-only), and every issued document has its snapshot (the M7 numbers equal P3's)
select 'M2-DUE' as backfill, count(*) from public.purchase_invoices i join public.suppliers s on s.company_id = i.company_id and s.id = i.supplier_id
 where i.number is not null and i.due_date is null and s.payment_terms_days is not null              -- 0
union all select 'M5-TYPE', count(*) from public.customers where customer_type is null                -- 0
union all select 'M7 sales_invoices', count(*) from public.sales_invoices where party_snapshot is null and posted_at is not null
union all select 'M7 sales_returns', count(*) from public.sales_returns where party_snapshot is null
union all select 'M7 sales_quotes', count(*) from public.sales_quotes where party_snapshot is null and status <> 'draft'
union all select 'M7 purchase_invoices', count(*) from public.purchase_invoices where party_snapshot is null and posted_at is not null
union all select 'M7 purchase_returns', count(*) from public.purchase_returns where party_snapshot is null
union all select 'M7 purchase_orders', count(*) from public.purchase_orders where party_snapshot is null and status not in ('draft', 'cancelled')
union all select 'M7 vouchers', count(*) from public.vouchers v where v.party_snapshot is null and v.posted_at is not null
   and v.party_type in ('customer', 'supplier')
   and (exists (select 1 from public.customers c where v.party_type = 'customer' and c.company_id = v.company_id and c.id = v.party_id)
        or exists (select 1 from public.suppliers s where v.party_type = 'supplier' and s.company_id = v.company_id and s.id = v.party_id));
                                                                   -- 9 rows, every count 0 (an issued document without party_snapshot: none)
select (select count(*) from public.sales_invoices where party_snapshot is not null) as si,
       (select count(*) from public.vouchers where party_snapshot is not null) as vouchers;        -- = P3 (today si = 14)

-- A7 the triggers are back on: the seven party_snapshot triggers exist, and no trigger was left disabled by a backfill
select count(*) from pg_trigger where not tgisinternal and tgname = 'party_snapshot' and tgenabled = 'O';          -- 7
-- the P7 query again                                                                                              -- 0 rows

-- A8 no snapshot carries a national ID or bank data (a check refuses it; this reads it)
select count(*) from (
  select party_snapshot from public.sales_invoices union all select party_snapshot from public.sales_returns
  union all select party_snapshot from public.sales_quotes union all select party_snapshot from public.purchase_invoices
  union all select party_snapshot from public.purchase_returns union all select party_snapshot from public.purchase_orders
  union all select party_snapshot from public.vouchers) x
 where x.party_snapshot ?| array['national_id', 'bank_name', 'bank_account_no', 'iban'];         -- 0
```

Then: Supabase advisors (security, performance) on production; any new finding goes to the owner before the deploy is announced.

## 4. Known limits (tell the owner before the apply)

- No file has a down migration; the database only moves forward (`docs/ops/rollback.md`). **Rollback note for this batch:**
  - a block that fails leaves nothing of that file (one transaction per block); production stays at the previous file and the old app
    keeps working on it. Do not deploy the new app until all 7 files are in (§0 step 3);
  - after the apply, the app can be rolled back in Vercel (`rollback.md` §1): the old app works on the new database (it reads nothing new,
    and `customers` by named columns). What it does not do meanwhile: it does not show the new fields, and the documents it posts still get
    their `party_snapshot` from the database trigger (the trigger, not the app, writes it), so nothing is lost for the new app's return;
  - a wrong migration is answered by a new, reviewed migration (`rollback.md` §3). Do not drop the new columns by hand: the backfilled
    `customer_type` and `party_snapshot` values cannot be rebuilt as they were (a snapshot is the party on the day of the backfill), and
    `employee_identity` / `supplier_bank` hold data typed after the deploy. A restore (`rollback.md` §4) is for a disaster only.
- The national ID of a customer is readable only through `customer_national_id` (sales.customers.manage): any later migration that adds a
  column to `customers` must grant it to `authenticated` explicitly (file 05 H).
- The perf workflow of T005 does not measure the M7 backfill; the 0.1 ms per invoice figure is from the local harness, not production.

## 5. Cleanup

The owner drops the staging schema in the SQL editor: `drop schema mizan_stage cascade;`
