# Applying the T007c request-id migrations to production (batch 8)

Owner/controller runbook for the two migrations of branch `feat/create-request-id`: every create that had no request id takes one, so a
create repeated after a lost answer, or pressed twice at once, makes one record; and a draft a colleague changed is not replaced unseen. It
is modelled on `docs/ops/apply-t007b-migrations.md` section for section. Nothing here is run by CI. Every check is read-only. The release
order (CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| batch | files | production before | production after |
|---|---|---|---|
| 8 (T007c) | `20270122000007`, `20270122000008` (2 files) | `20270122000006` (99 ledger rows) | `20270122000008` (101 ledger rows) |

**Ledger counts.** The repository holds 98 migration files up to `20270122000006` and 100 up to `20270122000008`; the local harness has one
ledger row per file. Production has one old row, `20261215174432`, with no file in the repository: **99 before, 101 after**. Anything else in
P1 is a stop.

| # | apply file | md5 of the migration | runs only after | what it does |
|---|---|---|---|---|
| 01 | `01_20270122000007_create_request_id.sql` | `3d237a14098a75172a21b43775863c07` | `20270122000006` | new table `private.create_requests` (RLS on, no grant), helpers `private.create_claim`, `private.create_keep`; new RPCs `admin_subscription_extend_v2`, `barcode_generate_v2`; 20 creates redefined to accept `request_id` in their payload |
| 02 | `02_20270122000008_draft_expected_version.sql` | `dbaa712ec474e67438d5db44e7584686` | `20270122000007` | helper `private.draft_unchanged`; the four draft saves accept `expected_updated_at` and answer `updated_at`; `onboarding_create_company` answers `replayed` |

The batch adds **2 public RPCs** (`scripts/rpc-signatures.json`: 189 → 191), 3 private functions and 1 private table; **no policy, no
permission, no error code, no backfill, no trigger, no change to an existing row**. No existing signature changes. 25 functions get new
bodies: outside the marks `/*rq>*/ … /*<rq*/` each is byte for byte the body it replaces (`scripts/__tests__/request-id-bodies.test.mjs`
strips the marks and compares with the latest earlier migration).

## 0. Order, and when

1. CI fully green on the final commit (db, db-upgrade, types-drift, e2e, bundle-size).
2. §1 on production; **P2 must give the expected md5 for all 25 rows**.
3. Apply the 2 files **in order, one Run per file** (§2), then §3.
4. **Apply both files BEFORE the Vercel deploy, never after.** What each function of the database as it is now does with the new app's keys
   (measured on the local harness at `20270122000006`, one call each):

   | new key | the old function REFUSES it (a validation message, nothing recorded) | the old function IGNORES it (the call goes through) |
   |---|---|---|
   | `request_id` | `supplier_upsert`, `employee_upsert`, `employee_salary_set`, `employee_component_set`, `stock_voucher_reason_upsert`, `department_upsert`, `leave_type_upsert`, `payroll_line_adjust`, `admin_plan_upsert`, `admin_payment_method_upsert` | `customer_upsert`, `item_upsert`, `unit_upsert`, `item_category_upsert`, `price_list_upsert`, `account_upsert`, `cash_account_upsert`, `tax_upsert`, `branch_upsert`, `warehouse_upsert` |
   | `expected_updated_at` | `sales_invoice_save_draft`, `purchase_invoice_save_draft` | `voucher_save_draft`, `journal_save_draft` |
   | `admin_subscription_extend_v2`, `barcode_generate_v2` | do not exist: «not found» from the API, nothing recorded | |

   - Where `request_id` is ignored **a press repeated after a lost answer makes a second record, silently** (a table that allows one of a
     name or code refuses it instead), and the new app no longer looks for the first by its name: worse than today, and nothing shows it.
   - Where `expected_updated_at` is ignored a colleague's change to the draft is replaced unseen, as today. Where it is refused no existing
     sale or purchase draft can be saved.
5. **The other way round is safe:** the build now in production works on the full batch. It sends neither key, and without them every function
   does what it did. The only difference it sees is one more key (`updated_at`, `replayed`) in five answers, which it does not read.
   A page opened before the deploy keeps the old build's behaviour until it is reloaded.
6. Supabase advisors (security and performance) after the apply, then the smoke test of §4.

**Quiet window.** Both files hold their locks for milliseconds; still choose a quiet hour of about 10 minutes, with P2 and P7 again just before
file 01. Each file sets `set local lock_timeout = '5s'`: a file that meets a long transaction stops, and nothing of it stays. Take a dump
first (`docs/ops/backup-restore.md` §1).

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select max(version) from supabase_migrations.schema_migrations;                                   -- = '20270122000006'
select count(*) from supabase_migrations.schema_migrations;                                        -- 99
select version from supabase_migrations.schema_migrations where version > '20270122000006';      -- 0 rows

-- P2 THE REDEFINITION PRE-CHECK: compare every md5 with the column «before» of the table below. A different one: STOP. Another migration or
--    a dashboard edit changed that function, and this batch would undo it; the migration is rebuilt on the newer body first.
select n.nspname || '.' || p.proname as fn, md5(p.prosrc) as md5, p.prosecdef, p.proconfig
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname in ('account_upsert', 'admin_payment_method_upsert', 'admin_plan_upsert', 'branch_upsert', 'cash_account_upsert', 'customer_upsert', 'department_upsert', 'employee_component_set', 'employee_salary_set', 'employee_upsert', 'item_category_upsert', 'item_upsert', 'journal_save_draft', 'leave_type_upsert', 'onboarding_create_company', 'payroll_line_adjust', 'price_list_upsert', 'purchase_invoice_save_draft', 'sales_invoice_save_draft', 'stock_voucher_reason_upsert', 'supplier_upsert', 'tax_upsert', 'unit_upsert', 'voucher_save_draft', 'warehouse_upsert')
 order by 1;                                                                                       -- 25 rows, prosecdef = true on all

-- P3 no name collisions
select to_regclass('private.create_requests');                                                     -- null
select p.proname from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
   and p.proname in ('create_claim', 'create_keep', 'draft_unchanged', 'admin_subscription_extend_v2', 'barcode_generate_v2');   -- 0 rows

-- P4 the signatures the two new RPCs call
select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace
   and p.proname in ('admin_subscription_extend', 'barcode_generate') order by 1::text;
-- admin_subscription_extend(uuid,integer,text)
-- barcode_generate(uuid,uuid)

-- P5 no overloads
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows

-- P6 baselines to compare after
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- only public_document_view

-- P7 nothing long-running (again just before file 01)
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows

-- P8 who runs the files; `unique nulls not distinct` needs Postgres 15 or newer
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');   -- postgres, false, 17.x
```

**The 25 bodies** (`md5(prosrc)`, measured on the local harness; the text is the migration's own, so the Postgres version does not matter):

| file | function | before (P2) | after (A3) |
|---|---|---|---|
| 01 | `public.account_upsert` | `455dae5de6f835beed119b44da57b323` | `3d27a2cc0ae2218899c57da13c8749b0` |
| 01 | `public.admin_payment_method_upsert` | `cb8569577991039bae66bfd5de5595b1` | `69ccbc10525c53c5a48b34059a8a2444` |
| 01 | `public.admin_plan_upsert` | `2a1f20e0df603cab3df31d6dbd23c362` | `9ebf8804ef9a2c2ba503a8e013cb5cfe` |
| 01 | `public.branch_upsert` | `9da62dace369bd83ead6b7c9adc5c022` | `a0009569dc40c80cc910d2cd6a2ddb6f` |
| 01 | `public.cash_account_upsert` | `d272350639866333b50381569a2bb1b1` | `8e7bf331b29962638e276d487207ebed` |
| 01 | `public.customer_upsert` | `6f5e2eb7a0b1b0c8af0a1e5b540bdc62` | `149ffb579306deac48fe66cf9ae36b26` |
| 01 | `public.department_upsert` | `69e43844f3863f5a848239ae9f935ed5` | `9ab0bb325d03140b7506cadedb588496` |
| 01 | `public.employee_component_set` | `6d62882bbd1c5e75b82d16b3f302d0a0` | `0999cc0e3e678bcb77659bc893bd6051` |
| 01 | `public.employee_salary_set` | `dc8406d430276aee2d856aac77b7f7e6` | `72f821db085f798c6f3234439a96cff9` |
| 01 | `public.employee_upsert` | `f30444ad10b860b023cad5534df7bc20` | `00fa9eb9727ef63f92512064c1635151` |
| 01 | `public.item_category_upsert` | `b18f4836c4bba1228de876a07aa04b5e` | `f3600107d3d142cdbc6cbbe13fed34a3` |
| 01 | `public.item_upsert` | `dc337830de83ed3f7629cbe0212eb3bf` | `5b7c9f913157e806a4a11a139091ef22` |
| 02 | `public.journal_save_draft` | `42d56267a6261848f86fef134570211d` | `0dd1e2dfdb98f7364c6802e8319a880e` |
| 01 | `public.leave_type_upsert` | `45cfea0fad7f126ff29146fcf311b258` | `cb06c47a3223d89b8f2e0b5fa237d20b` |
| 02 | `public.onboarding_create_company` | `63367c054d403064008bbff4bf99f883` | `7b26b9de4f9fae24b45104af2dc428aa` |
| 01 | `public.payroll_line_adjust` | `31bda93eeffc4a848d454fad32e5deba` | `2f139e96f589e4d6287181656c70c7ef` |
| 01 | `public.price_list_upsert` | `87f47441ab8c41699f0fc70e89e1210f` | `2ff4e3416de86cb7a8793f0ff928460b` |
| 02 | `public.purchase_invoice_save_draft` | `a8b38b3df05b154821f52e1b15a3d57e` | `883f9b617f38330f346ae7110e462306` |
| 02 | `public.sales_invoice_save_draft` | `7408c624ee238d9472272de96ead6dff` | `f81ec546f2e021aefa09a37da2ca3d98` |
| 01 | `public.stock_voucher_reason_upsert` | `29cd749e9aed4522d490ac2e6bc1e490` | `08385b1d26cc60376445bc281467f886` |
| 01 | `public.supplier_upsert` | `3e2e9e5ea5bc2d445c01ed14310b2e1e` | `ab0dfa4882e18ac35e0b45ee92c1b405` |
| 01 | `public.tax_upsert` | `88f1e2e00064b83d67831d0fcc34c6a0` | `4f2d3298096cbd0e8ab8d8e9e061ff3b` |
| 01 | `public.unit_upsert` | `bfb660ac459598ce0e31f0050a8c7622` | `82e7fe2f9c85c351317359569b0dc771` |
| 02 | `public.voucher_save_draft` | `9a140c7e900f57b062aad38da1478004` | `34bafe1bc1d5f39eeaaddfe9f760206b` |
| 01 | `public.warehouse_upsert` | `6bd74a869f63ac9ab706e21d351914b4` | `149bc02783edf7b1cd0f394eeaed3030` |

**P9 schema fingerprint (controller).** Run the query of §3 A2 now. The local reference at `20270122000006` (equal to the «after» values of
`apply-t007b-migrations.md` §3) is:

| part | count | fingerprint |
|---|---|---|
| F1 functions | 312 | `942eaa609b083afe314cf3f7926abb82` |
| F2 columns | 1661 | `1f2c5f464255ff0d4a0f3ddfc4ffe0ef` |
| F3 policies+triggers | 351 | `99016cb11703dee55943302cf3e8f7f3` |

Different: do not apply until the difference is found.

**Lock time.**

| file | statement | lock | cost |
|---|---|---|---|
| 01 | `create table private.create_requests` with a foreign key to `public.companies` | **`SHARE ROW EXCLUSIVE` on `public.companies` until the file commits**: reads go on, a write to a company row waits | the new table is empty, nothing is scanned |
| 01, 02 | `create [or replace] function` | catalog rows only | a call already running finishes with the old body |

The whole of file 01 took 0.11 s and file 02 0.07 s on the local harness.

**Size after.** One row of a few hundred bytes for each record made by hand (customers, items, units…), never for a till's or a sale's line.
Rows are never removed by age: removing one would let a page left open longer than that record twice. A company's rows go with the company;
the platform's own (plans, payment methods, extensions: `company_id` null) stay for good, a few a month.

**What a row says.** No amount and no account number, and of a warning only its code and field. But `request_hash` is an unsalted md5 of the
payload, which may hold a salary: who can read the table could find the amount by trying amounts. Only the database's owner can read it
(RLS on, no grant to `anon`, `authenticated` or `service_role`), and the owner reads the salaries themselves.

## 2. The apply (self-checking apply files)

Each apply file is one `do` block: the migration's text byte for byte, the guards, `execute`, and the ledger row, in one transaction. It
applies whole or not at all, and refuses to run on a second Run, on altered or cut text, and in the wrong order. The messages and what to do
about each are in `docs/ops/apply-t007b-migrations.md` §2 (the same generator).

1. **Build the files** (controller, at the commit being applied; the output directory is outside the repo):
   ```
   node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/2027012200000[78]_*.sql' --prev 20270122000006 \
       --out /path/outside/the/repo/t007c-apply --label T007c
   ```
   Expect exactly 2 lines with the md5 of the table above, prev `20270122000006` and `20270122000007`. Done on the local harness with these
   very files: file 02 first refused, an altered text refused, both applied in order, a second Run of each refused, and the schema `pg_dump`
   and the fingerprint equal to a database migrated normally.
2. **Run them** (owner, Supabase → SQL editor, production project): the WHOLE of `01_…sql` (about 238 KB: check that the last line is pasted;
   the md5 guard refuses a cut text), Run, `Success. No rows returned`. Then `02_…sql` (about 129 KB) in its own Run.
3. §3. If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless; the two new RPCs need it if the API has not seen them yet).

## 3. After the apply (read-only)

```sql
-- A1 ledger
select version, name from supabase_migrations.schema_migrations where version > '20270122000006' order by 1;
                                -- 2 rows: 20270122000007 create_request_id, 20270122000008 draft_expected_version
select count(*), max(version) from supabase_migrations.schema_migrations;                            -- 101, '20270122000008'

-- A2 schema fingerprint (controller; the same query as P9)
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
-- F1 functions          317   64b6c394a3c842dca7f98c56d1556e31
-- F2 columns            1669  07718f1baba0e09733c38e1a34247353
-- F3 policies+triggers  351   99016cb11703dee55943302cf3e8f7f3   (unchanged)

-- A3 the P2 query again: every md5 is the column «after» of §1's table. And the five new functions:
select n.nspname || '.' || p.proname as fn, md5(p.prosrc), p.prosecdef,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth, has_function_privilege('anon', p.oid, 'EXECUTE') as anon
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where p.proname in ('create_claim', 'create_keep', 'draft_unchanged', 'admin_subscription_extend_v2', 'barcode_generate_v2')
 order by 1;                     -- auth = true on the two public ones only; anon = false on all five
-- private.create_claim                           c06de9885de8fc57451e0c86e23627fa  f
-- private.create_keep                            aeedfaf7189480e577dcd271f13fa3d5  f
-- private.draft_unchanged                        7ca6e8b2c13f5cea2d51635b6ae33e15  f
-- public.admin_subscription_extend_v2            2b8d872129e3cbab2ba4c2447a1e4f18  t
-- public.barcode_generate_v2                     6fbcef7a2e3524bf4c091ae881e66a37  t

-- A4 the table: RLS on, no policy, no grant, empty
select relrowsecurity from pg_class where oid = 'private.create_requests'::regclass;                  -- t
select grantee, privilege_type from information_schema.role_table_grants
 where table_schema = 'private' and table_name = 'create_requests' and grantee in ('anon', 'authenticated', 'PUBLIC');   -- 0 rows
select count(*) from private.create_requests;                                                         -- 0 until the new app is deployed

-- A5 = P5 (0 rows) and = P6 (only public_document_view)
```

The RPCs start with `private.authorize`, so they cannot be called from the SQL editor (`NOT_AUTHENTICATED`); §4 confirms them from the app.
Then the Supabase advisors. `private.create_requests` has RLS and no policy on purpose (only the definer functions reach it): an advisor note
«RLS enabled, no policy» for it is expected.

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. Add a customer, an item, a unit and a branch: each is recorded once. `select rpc, count(*) from private.create_requests group by 1` has a row for each.
2. **A lost answer.** In the browser's developer tools set the network to «Offline» right after pressing «احفظ» on a new customer, then back
   to online and press again with nothing changed: the customer's page opens with «مسجّل من قبل، ولم يُسجَّل مرة أخرى.», and the list has him
   once. (If the request itself never left, he is simply recorded: also once.)
3. **A second one meant.** Add another customer with the same name: recorded with no question.
4. Generate a barcode for an item: one barcode. In the admin panel extend the test company by one month: the end moves by one month, once.
5. **A draft of two.** Two members open the same draft invoice; the first saves; the second is told that another user changed it, with a link,
   and nothing is written until the second presses again.

## 5. Known limits and rollback

- A payroll run and a member's invite take no request id: the database allows one of each already. After a lost answer the app names the one it finds.
- The same user's own later change to a draft is not refused (it is the press whose answer was lost, or a second window of theirs).
- **No rollback by migration** (`docs/ops/rollback.md`): a file that is refused leaves nothing of itself. After the apply the app can be rolled
  back in Vercel to the previous build at any time: it works on the new database (§0 step 5). What is lost then is only the protection: that
  build does not send the id. Do not drop the table or the functions by hand; a wrong migration is answered by a new, reviewed one.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5; build them again.
