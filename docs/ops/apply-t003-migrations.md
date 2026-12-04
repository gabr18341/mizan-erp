# Applying the T003 migrations (20261218000001 … 20261218000012) to production

Owner/controller runbook for the one deploy that brings the inventory branch's twelve migrations to the hosted project. Nothing here is run
by CI. **Order: migrations first, then merge and deploy the app** (the shell reads `my_effective_permissions`, which exists only from 12 on).
Every check below is read-only; the apply itself is the project's staging method described in §2 (the CLI's `db push` is not used).

## 0. When

- A quiet hour. Only migrations **02, 05 and 12** set `lock_timeout = '5s'`; if one of them meets a long transaction it stops (each file is
  one transaction, nothing of it stays) and is simply run again. The other nine use the server's default.
- The repo's harness is green on the commit being applied (`run-db.sh`, `run-upgrade.sh`, `run-guards.sh`), and the PR's CI is green.

## 1. Before the apply (read-only)

```sql
-- 1. where production is: 26 rows, newest 20261217000001, nothing of this branch
select count(*), max(version) from supabase_migrations.schema_migrations;
select version from supabase_migrations.schema_migrations where version >= '20261218';            -- expect 0 rows

-- 2. no object of 01..12 exists yet (a partial earlier apply would make the guards/backfills meet unexpected state)
select to_regclass('public.units'), to_regclass('public.items'), to_regclass('public.stock_moves'), to_regclass('public.item_costs'),
       to_regclass('public.stock_transfers'), to_regclass('public.stock_counts'), to_regclass('public.stock_adjustments'),
       to_regclass('mizan_stage.chunks');                                                           -- all null
select n.nspname, p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private')
   and p.proname in ('my_effective_permissions', 'stock_transfer_destinations', 'qty_fraction_check', 'unit_upsert', 'item_upsert',
                     'import_items_rows', 'opening_stock_rows', 'stock_transfer_save_draft', 'stock_transfer_receive', 'stock_count_record',
                     'stock_adjustment_save_draft', 'apply_stock_move', 'lock_items');               -- expect 0 rows

-- 3. drift: EVERY production function this branch replaces is what main left there (no hand edit on production).
--    The 28 functions defined by the migrations up to 20261217000001 and created again by 20261218000001..12:
select p.oid::regprocedure::text as fn, md5(pg_get_functiondef(p.oid)) as def_md5, md5(p.prosrc) as src_md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname || '.' || p.proname in (
   'private.audit_strip', 'private.opening_rows', 'private.report_ledger', 'private.verify_approval', 'public.account_deactivate',
   'public.account_mapping_set', 'public.account_upsert', 'public.audit_log_list', 'public.company_update_settings', 'public.journal_post',
   'public.journal_reverse', 'public.journal_save_draft', 'public.onboarding_create_company', 'public.opening_balances_apply',
   'public.opening_balances_undo', 'public.opening_balances_validate', 'public.report_balance_sheet', 'public.report_cash_movement',
   'public.report_fx_differences', 'public.report_general_ledger', 'public.report_income_statement', 'public.report_interbranch',
   'public.report_tax', 'public.report_trial_balance', 'public.role_override_set', 'public.tax_upsert', 'public.voucher_post',
   'public.voucher_save_draft')
 order by 1;                                                                                         -- 28 rows, compare with the table below

-- 4. the inputs of the guards of 02 (T003-CA) and 05 (T003-CC): they read accounts / account_mappings, which exist on production.
--    Eyeball: the types and sides are what those guards require (02 adds is_control, so it is not filtered here)
select a.company_id, a.code, m.key, a.type, a.system_key
  from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
 where m.key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit', 'ar', 'ap', 'inventory');

-- 5. the companies, and no traffic that could hit the 5 s lock timeout of 02 / 05 / 12
select id, settings ->> 'activity_type', status from public.companies;
select pid, state, xact_start, left(query, 80) from pg_stat_activity
 where datname = current_database() and state <> 'idle' and pid <> pg_backend_pid();               -- expect none long-running
```

**Expected values for check 3** (`src_md5` = md5 of the stored body, independent of the server version; `def_md5` = md5 of
`pg_get_functiondef`, computed on PostgreSQL 16.15: on production's PostgreSQL 17 the reconstructed text may differ in layout, so a
`def_md5` difference with an equal `src_md5` is a version difference, not drift — then also compare `pg_get_function_arguments(oid)` and
`proconfig`). How they were produced: a database built by the repo's harness (`/home/claude/dbharness`, `fresh_db` + `apply_migrations`) from
**only main's 26 migrations** (`git show origin/main:supabase/migrations/<file>` for every file of `git ls-tree origin/main supabase/migrations/`),
then the query of check 3 on it.

| function | def_md5 (PG16) | src_md5 |
|---|---|---|
| `account_deactivate(uuid,uuid)` | `8ab043fa51c03295bf23aae1c51e0112` | `48da5a0473071a331c002234d4353a3f` |
| `account_mapping_set(uuid,text,uuid,uuid)` | `be1b89dc12f82413549d747061bfccfe` | `5f28a9fc0e6dac33602c185e4306f6b2` |
| `account_upsert(uuid,jsonb)` | `e2395f926b03769e245eed89420d01b3` | `a5599c5cf8e7e8052a64d5e844b9069c` |
| `audit_log_list(uuid,jsonb)` | `3f773223fcc49c20db51eb28c00fae17` | `a73bf931c0e1b0492b758fa98ce74469` |
| `company_update_settings(uuid,jsonb)` | `1bed06de99af13f0eebdf7ba445ceca9` | `7a93652b71a1197f0e8c4be20c444eb9` |
| `journal_post(uuid,uuid)` | `e8629be23d8644bb786bba34581164d6` | `c862c05220017a5350aa2afd8239b638` |
| `journal_reverse(uuid,uuid,text)` | `37f55444c246575b47be21647cf8de7d` | `712eee5d820b7f42853749de741d53c1` |
| `journal_save_draft(uuid,jsonb)` | `f9727eeaaa91586534b6c7a1e9a4dbaf` | `b61a56bf0636e500cf08bc720907702e` |
| `onboarding_create_company(jsonb)` | `f94185babcbab3e4f00d9648cb334a8a` | `33cd464e358cdf6d9f536eae375ff0bf` |
| `opening_balances_apply(uuid,jsonb)` | `e86a5b3c188018a87748caf1cabf0953` | `9b0aa64ec0f55622aaeb841323c3c2b5` |
| `opening_balances_undo(uuid,text)` | `7f8cbe71f3c1eb1639cdc0f6fa422c12` | `7c1c413cdddb6a407d7a82343305f389` |
| `opening_balances_validate(uuid,jsonb)` | `0497ba694dd7b718b609e3971ca85f90` | `1657c7c5298d05dba360b41843f01097` |
| `private.audit_strip(jsonb)` | `cd0608bbc47f94a806c6de7c376d1998` | `474f3f567af29814aec909a461ea7218` |
| `private.opening_rows(uuid,jsonb)` | `4734e3dbf5784809fb6594d72bf1175d` | `cc9961bbde51c26b9e4ba81ff9ec7fd5` |
| `private.report_ledger(uuid,uuid[],date,date,boolean,uuid[],text[],boolean,boolean)` | `508768d6f5612271ef3c6c22eccd00e5` | `7c7858ac7a3c294ece0dbde83584e589` |
| `private.verify_approval(uuid,jsonb,text)` | `f0b14eb28330657ea8dd7e6d4839b21c` | `5f9c6292e38a959489ca627b20fabb6b` |
| `report_balance_sheet(uuid,jsonb)` | `aeef2a43f1a8e29d97d5e5e33b44a3c0` | `025a196dae7907849d9f2c3e95b5c8ed` |
| `report_cash_movement(uuid,jsonb)` | `a74ea62cdfe7fb5cc53939bd137cb8d9` | `8fce5c36362842f6f2b70a93a3e0c5b9` |
| `report_fx_differences(uuid,jsonb)` | `ba4d233fa83cfade767aaa657dc86940` | `fa7cea3ed5ed8be4c5a529e1bcfb61c2` |
| `report_general_ledger(uuid,jsonb)` | `c441bfcd84022f8f02e74822d163c8b3` | `1f5bac2c48cd9e4c0a9b6a8876292e40` |
| `report_income_statement(uuid,jsonb)` | `49ccc62bb589a13f64de2952dd28b2ab` | `10ed702cba73d664390119ac91c0b331` |
| `report_interbranch(uuid,jsonb)` | `808d2f039fdf288b62ce0811d03cb1cd` | `b54d0be5d6585f9e17e8941e96022136` |
| `report_tax(uuid,jsonb)` | `e30666af2ca4c3d177044ca2f22ae5fa` | `f91c1672ecd0adcf9534e6c6c8511ef1` |
| `report_trial_balance(uuid,jsonb)` | `aaa41a3e809525b699591e04822cf733` | `cc0b7c288a4c7b5580949d934392dcda` |
| `role_override_set(uuid,text,text,boolean)` | `3caee2dcc8aac2d2adbb8b34e3a1bce5` | `f3bfddae84cd84bc9132e3e478993bff` |
| `tax_upsert(uuid,jsonb)` | `c63023cb7df765bd5fec15a2cfe52c96` | `9bf23710d212e282f790a757ac16bfef` |
| `voucher_post(uuid,uuid)` | `0d2c65c7bf56b5543170561d3c382418` | `939797326b7c07a6e39756b98d229db9` |
| `voucher_save_draft(uuid,jsonb)` | `4817ebd0df3e9b10daf0ce9ad8d9596a` | `4d70b9abe6fe3e87fc89822ba88f2e73` |

Stop if any answer differs from what is written next to it, and find out why first.

## 2. The apply (production staging method)

1. **Staging table** (inert: no grants to the API roles, no functions), recreated for this deploy:
   ```sql
   drop schema if exists mizan_stage cascade;
   create schema mizan_stage;
   revoke all on schema mizan_stage from public, anon, authenticated;
   create table mizan_stage.chunks (file text not null, part int not null, body text not null, primary key (file, part));
   ```
2. **Chunks.** Each migration file is split into parts of at most about 6 KB, always at the end of a line that ends with `;`, and never
   between an `update …` and its `where` (a statement is never cut). Two characters do not survive the SQL editor's paste and are written as
   placeholders inside the chunks: a backslash followed by `u` → `@@MZBSU@@` (files 01, 02, 05, 11, 12) and a no-break space (U+00A0) →
   `@@MZNBSP@@` (file 05). Each part is inserted as `insert into mizan_stage.chunks values ('<file>', <n>, $mzchunk$…$mzchunk$);` (the
   migrations use only their own dollar tags — 12 uses `mz12_…` tags, no empty and no `q` tag — so `$mzchunk$` never closes early).
3. **One `do` block per migration, in order**, which:
   - reassembles the parts (`string_agg(body, '' order by part)`), restores `@@MZBSU@@` → backslash-u and `@@MZNBSP@@` → U+00A0;
   - compares `md5` of the **restored whole text** with the repo file's md5 (table below) and stops if they differ;
   - checks that `max(version)` in `supabase_migrations.schema_migrations` is the expected previous one (20261217000001 before 01, then the
     previous file's version) and stops otherwise;
   - `execute`s the restored text, then `insert into supabase_migrations.schema_migrations (version, name) values ('<version>', '<name>')`.
   The block is one transaction: a guard that fires (`T003-…` message) leaves nothing of that file. Read the message, fix what it names
   (or ask), and run the block again.
4. **Read-only verification** (§3), then the owner drops the staging schema in the SQL editor: `drop schema mizan_stage cascade;`.

Repo file md5s at the commit being applied (recompute with `md5sum supabase/migrations/202612180000*.sql` if the commit differs):

| file | md5 |
|---|---|
| `20261218000001_inv_catalog.sql` | `0e832559a9d3216ee01d317a32e7a43d` |
| `20261218000002_acc_control_accounts.sql` | `336d4842f47b375faf06cefccc022e8e` |
| `20261218000003_inv_scale_barcode.sql` | `70f7772db7a53c069914783f683737a3` |
| `20261218000004_inv_stock_engine.sql` | `4d214933b4f89f3abc391f310ded9646` |
| `20261218000005_acc_cost_confidentiality.sql` | `38ba552356d2e5e6fdf1f73869bdd6f7` |
| `20261218000006_inv_opening_stock.sql` | `be916439f72936f080c5b8c29accd44e` |
| `20261218000007_inv_transfers.sql` | `3801be5375763aeed1f89ae915852583` |
| `20261218000008_platform_approval_context.sql` | `a2002bd476f03b3cd0d4f40149023e96` |
| `20261218000009_inv_counts.sql` | `2890b439917e160fc04c8b0d93c5c6b0` |
| `20261218000010_inv_adjustments.sql` | `feabadc59aada2dac7d03fa3ecda7b83` |
| `20261218000011_inv_imports_reports.sql` | `2509c36dc6fcc04d2811ad1b6cda2b01` |
| `20261218000012_inv_ui_reads.sql` | `e0aca2fb10d2532dca32c8ee62b5f499` |

## 3. After the apply (read-only)

```sql
-- 38 migrations, the newest 20261218000012
select count(*), max(version) from supabase_migrations.schema_migrations;

-- O22: the seeded units' flags (BACKFILL T003-12) — جرام/كيلو/لتر true, حبة/كرتونة false
select company_id, name_ar, allows_fractions from public.units order by company_id, name_ar;
select count(*) from audit.log where table_name = 'units' and action = 'update';                    -- 3 per company with the seeded units
-- (the backfill also switches on a unit that holds a recorded fraction, the base unit of an item with a non-integer factor (R52) and the
--  base unit of an item whose line has a fractional base quantity (R54); production has no items yet, so only the three above. A unit
--  switched on that way for a whole company can be turned off again by the owner in the units screen once the items' factors or lines are
--  fixed: unit_upsert refuses while anything open still needs it.)

-- the two new reads: STABLE with a 15s timeout, not executable by anon
select p.proname, p.provolatile, p.proconfig from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('my_effective_permissions', 'stock_transfer_destinations');  -- s, s
select has_function_privilege('anon', 'public.my_effective_permissions(uuid)', 'execute'),
       has_function_privilege('anon', 'public.stock_transfer_destinations(uuid)', 'execute');      -- false, false

-- the private rule (O22 + R54) is not executable by the API roles and is not security definer
select p.prosecdef, has_function_privilege('authenticated', p.oid, 'execute')
  from pg_proc p where p.oid = 'private.qty_fraction_check(uuid,uuid,uuid,numeric,numeric)'::regprocedure;   -- false, false

-- nothing breaks the rules the guards check (all 0)
select count(*) from public.items i join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
  join public.units u on u.company_id = i.company_id and u.id = i.base_unit_id
 where iu.factor <> trunc(iu.factor) and not u.allows_fractions;
select count(*) from public.stock_transfer_lines l join public.items i on i.id = l.item_id join public.units u on u.id = i.base_unit_id
 where l.base_qty <> trunc(l.base_qty) and not u.allows_fractions and not (i.is_weighed and l.base_qty = round(l.base_qty, 3));
select count(*) from public.stock_balances sb where sb.qty <> 0;                                     -- 0 on production today
```

Then run the query of `scripts/check-rpc-signatures.ts` against production and compare it with `scripts/rpc-signatures.json` (the same
functions, arguments, results and security mode). Then drop `mizan_stage` (§2.4), and only then merge and deploy the app.
