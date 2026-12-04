# Applying the T003 migrations (20261218000001 … 20261218000012) to production

Owner runbook for the one deploy that brings the inventory branch's twelve migrations to the hosted project. Nothing here is run by CI;
every query below is **read-only** and is run by hand in the Supabase SQL editor (or `psql` with a read-only role) — before the apply,
then after it. The apply itself follows the project's usual staging method (migrations before the merge; the app is deployed only after
the database has them: the shell reads `my_effective_permissions`, which exists only from migration 12 on).

## 0. When

- A quiet hour: the migrations run with `lock_timeout = 5s`; a long transaction on the same tables makes a migration stop (it changes
  nothing then: each file is one transaction) and it is simply run again.
- The repo's harness is green on the commit being applied (`run-db.sh`, `run-upgrade.sh`, `run-guards.sh`), and the CI of the PR is green.

## 1. Before the apply (read-only)

```sql
-- 1. where production is: 26 rows, newest 20261217000001, nothing of this branch
select count(*), max(version) from supabase_migrations.schema_migrations;
select version from supabase_migrations.schema_migrations where version >= '20261218';            -- expect 0 rows

-- 2. no object of 01..12 exists yet (a partial earlier apply would make the guards/backfills meet unexpected state)
select to_regclass('public.units'), to_regclass('public.items'), to_regclass('public.stock_moves'), to_regclass('public.item_costs'),
       to_regclass('public.stock_transfers'), to_regclass('public.stock_counts'), to_regclass('public.stock_adjustments');   -- all null
select n.nspname, p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private')
   and p.proname in ('my_effective_permissions', 'stock_transfer_destinations', 'qty_fraction_ok', 'unit_upsert', 'item_upsert',
                     'import_items_rows', 'opening_stock_rows', 'stock_transfer_save_draft', 'stock_transfer_receive', 'stock_count_record',
                     'stock_adjustment_save_draft', 'apply_stock_move', 'lock_items');               -- expect 0 rows
select column_name from information_schema.columns where table_schema = 'public' and table_name = 'units';  -- expect 0 rows

-- 3. the functions that 01/05/12 replace are what main left there (no hand edit on production):
--    compare each md5 with the same query on a local database migrated to main
select md5(prosrc), pg_get_function_arguments(oid), proconfig, proacl from pg_proc where oid = 'public.onboarding_create_company(jsonb)'::regprocedure;
select md5(prosrc) from pg_proc where oid = 'private.authorize(uuid,text,uuid,boolean)'::regprocedure;
select md5(prosrc) from pg_proc where oid = 'public.company_update_settings(uuid,jsonb)'::regprocedure;

-- 4. the inputs of the guards of 02 (T003-CA) and 05 (T003-CC): they read accounts / account_mappings, which exist on production.
--    Eyeball: the types and sides are what those guards require (02 adds is_control, so it is not filtered here)
select a.company_id, a.code, m.key, a.type, a.system_key
  from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
 where m.key in ('cogs', 'inventory_loss', 'inventory_adjust', 'goods_in_transit', 'ar', 'ap', 'inventory');

-- 5. the companies, and no traffic that could hit lock_timeout = 5s
select id, settings ->> 'activity_type', status from public.companies;
select pid, state, xact_start, left(query, 80) from pg_stat_activity
 where datname = current_database() and state <> 'idle' and pid <> pg_backend_pid();               -- expect none long-running
```

Stop if any answer differs from what is written next to it, and find out why first.

## 2. The apply

- The files are applied in order, each as one transaction, exactly as the CLI does (`supabase db push`, or the staging wrapper).
- A staging wrapper that sends a file in chunks asserts `md5(string_agg(chunk order by n)) = md5(<file>)` before it executes, and may use
  any dollar tag of its own: migration 12 uses only its own tags (`mz12_` followed by a name) — no empty tag and no `q` tag.
- The guards abort a migration with a message that names what is wrong (`T003-…` guard): nothing of that file is applied then. Read the
  message, fix the data it names (or ask), and run the file again. They never fire on production's data today (one company, no stock).

## 3. After the apply (read-only)

```sql
-- 38 migrations, the newest 20261218000012
select count(*), max(version) from supabase_migrations.schema_migrations;

-- O22: the seeded units' flags (BACKFILL T003-12) — جرام/كيلو/لتر true, حبة/كرتونة false
--      (R52 would also switch on the base unit of an item with a non-integer factor; production has no items yet)
select company_id, name_ar, allows_fractions from public.units order by company_id, name_ar;
select count(*) from audit.log where table_name = 'units' and action = 'update';                    -- 3 per company with the seeded units

-- the two new reads: STABLE with a 15s timeout, not executable by anon
select p.proname, p.provolatile, p.proconfig from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('my_effective_permissions', 'stock_transfer_destinations');  -- s, s
select has_function_privilege('anon', 'public.my_effective_permissions(uuid)', 'execute'),
       has_function_privilege('anon', 'public.stock_transfer_destinations(uuid)', 'execute');      -- false, false

-- the private rule is not executable by the API roles and is not security definer
select p.prosecdef, has_function_privilege('authenticated', p.oid, 'execute')
  from pg_proc p where p.oid = 'private.qty_fraction_ok(uuid,uuid,uuid,numeric)'::regprocedure;    -- false, false

-- nothing breaks the rules the guards check (both 0)
select count(*) from public.items i join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
  join public.units u on u.company_id = i.company_id and u.id = i.base_unit_id
 where iu.factor <> trunc(iu.factor) and not u.allows_fractions;
select count(*) from public.stock_balances sb join public.items i on i.id = sb.item_id where sb.qty <> 0;   -- 0 on production today
```

Then run the query of `scripts/check-rpc-signatures.ts` against production and compare it with `scripts/rpc-signatures.json` (the same
functions, arguments, results and security mode). Only then merge and deploy the app.
