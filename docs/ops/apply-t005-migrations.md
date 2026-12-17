# Applying the T005 migrations to production (batch 4)

Owner/controller runbook for branch `feat/t005` (purchases, HR and payroll, subscriptions, two-step for platform admins, performance).
Nothing here is run by CI. Every check is read-only; the apply itself is the staging method of `docs/ops/apply-t004-migrations.md` §2
(the CLI's `db push` is not used). The full release order (CI, settings, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`.

| batch | files | production before | production after |
|---|---|---|---|
| 4 | `20270120000001` … `20270120000014` (14 files, 301 parts at the default limit) | `20270113000024` | `20270120000014` |

The files, in the order they are applied. Parts and `enc_md5` come from `stage-migrations.py` with `--prev 20270113000024` (production's head: pos_categories applied 2026-12-17) at the final fix wave 2 commit (file 06 changed last there; the migrations are unchanged after it); **re-run it at the commit you apply and compare** (§2). A file whose `enc_md5` differs from this table was changed
after the runbook was written: stop and ask.

| # | file | parts | enc_md5 | what it does |
|---|---|---|---|---|
| 01 | `20270120000001_platform_launch_gaps.sql` | 12 | `77bb03483a0a5f50e6acc2b9dbb41513` | platform gaps: `pos_sync` drains sales made before read-only; `admin_member_clear_pins`, `admin_member_find`; customer import |
| 02 | `20270120000002_pur_suppliers.sql` | 27 | `6c2626508b8e15bc15c96b3d1109e3a8` | **guard: aborts on orphan supplier/employee parties**; suppliers, supplier openings, supplier import, party existence checks |
| 03 | `20270120000003_pur_orders.sql` | 14 | `edd6484ea2a1474175ecd59c0755e51d` | purchase orders, shortages to PO, share type `purchase_order` |
| 04 | `20270120000004_pur_invoices.sql` | 39 | `8a7b930930d1cc3b130c719b8a9cb6bd` | purchase invoices with landed costs, idempotent post, safe cancel; permission `purchases.rate.override` |
| 05 | `20270120000005_pur_returns.sql` | 13 | `9502fdcc732dbfbe76f581909d6ce9bd` | purchase returns and supplier credit notes |
| 06 | `20270120000006_pur_payments_reports.sql` | 36 | `469f0f7c6ff7d538b18c5b0281d16ba8` | supplier payments, AP aging, purchases summary, dashboard; `vouchers.discount_amount` (**scans `vouchers` under lock**) |
| 07 | `20270120000007_hr_core.sql` | 52 | `d09aa6bd1b2095bfbbb6605132d4e122` | HR core: 11 tables, attendance, leave, advances, employee import; backfills `hr_settings` and leave types per company |
| 08 | `20270120000008_hr_payroll.sql` | 39 | `9930a12c3cdbb33ac2ae21e22ea2ca28` | payroll runs, lines, adjustments, payments; `advance_cancel` |
| 09 | `20270120000009_hr_reports_payslip.sql` | 11 | `8cffecff42045ddd5c6a851c008b4519` | HR reports, payslip share type `payslip` |
| 10 | `20270120000010_hr_cash_privacy.sql` | 15 | `5dbc0c7ba2ebcf941d82bae35b9b95ca` | payroll and advance vouchers hidden from members without payroll rights |
| 11 | `20270120000011_platform_subscriptions.sql` | 18 | `f16632db6e141a18b06dc7e67d84e91d` | subscriptions: requests, credits, payment methods, platform settings, bucket `subscription-receipts` |
| 12 | `20270120000012_hr_settings_admin.sql` | 8 | `77ebc202e8f544408ebc6492718a22ae` | HR settings setters |
| 13 | `20270120000013_platform_admin_mfa.sql` | 11 | `45f3cd7b8685b33768c89136229e695e` | **two-step required for platform admins** (`/admin` closed until the new app is deployed) |
| 14 | `20270120000014_perf_t005_indexes.sql` | 6 | `eee9eefa7297f643f14df8250b2dd33d` | performance indexes (**`create index` on `stock_moves` and `sales_invoices`**); report functions |

The batch adds **55 public RPCs** (`scripts/rpc-signatures.json`: 129 → 184; listed in `docs/trd/03-rpc-catalog.md` §3.1, §8, §9), 30 tables
(28 `public`, 2 `private`; `docs/database.md` §5.1, §6.1) and one storage bucket. No existing signature changes.

## 0. Order, and when

1. CI fully green on the final commit (db, db-upgrade, types-drift, e2e, bundle-size). Dispatch the **perf** workflow by hand on that
   commit (`.github/workflows/perf.yml`; it is not part of CI's required checks) and keep its summary.
2. (TOTP is NOT turned on before the apply: it is enabled immediately before the merge and deploy, step 4; `docs/ops/security.md` §1.)
3. Apply the files **in order, one execution per file** (§2), with §1 before and §3 after.
4. Supabase → Authentication → Multi-Factor → **Authenticator app (TOTP) enabled**, then at once merge and deploy **right after** the last
   file; the platform admin enrolls immediately after the deploy (`docs/ops/security.md` §1, `production-deploy.md` D0, E1–E2). Between file 13 and the deploy `/admin` is closed for everyone (the RPCs answer
   `MFA_REQUIRED`, the old app has no `/two-step`); members are not affected. Between files 3/9 and the deploy the old app does not offer
   the new share types; nothing breaks.
5. Supabase advisors (security and performance) on production after the apply (controller), and the smoke test of `production-deploy.md`.

Run in a quiet hour. Every file sets `set local lock_timeout = '5s'`: a block that meets a long transaction stops, nothing of that file stays,
and the same block is run again. Take a dump first (`docs/ops/backup-restore.md` §1).

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger: production is at the batch-3 head and nothing is newer
select max(version) from supabase_migrations.schema_migrations;                                   -- = '20270113000024'
select version from supabase_migrations.schema_migrations where version > '20270113000024';      -- 0 rows

-- P2 no name collisions: tables, columns, bucket, indexes the batch creates
select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where (n.nspname, c.relname) in (('public','suppliers'), ('public','supplier_openings'), ('public','supplier_opening_lines'),
   ('public','purchase_orders'), ('public','purchase_order_lines'), ('public','purchase_invoices'), ('public','purchase_invoice_lines'),
   ('public','purchase_invoice_extra_costs'), ('public','purchase_returns'), ('public','purchase_return_lines'), ('public','departments'),
   ('public','employees'), ('public','employee_salary'), ('public','pay_components'), ('public','employee_components'), ('public','hr_settings'),
   ('public','leave_types'), ('public','leave_balances'), ('public','attendance_days'), ('public','employee_advances'),
   ('public','advance_installments'), ('public','payroll_runs'), ('public','payroll_lines'), ('public','payroll_adjustments'),
   ('public','payroll_payments'), ('public','payroll_payment_lines'), ('public','subscription_requests'), ('public','company_credit_movements'),
   ('private','payment_methods'), ('private','platform_settings'), ('public','sales_invoices_posted_idx'), ('public','stock_moves_source_cov_idx'));
                                                                                                    -- 0 rows
select table_schema, table_name, column_name from information_schema.columns
 where (table_schema, table_name, column_name) in (('public','vouchers','discount_amount'), ('private','settlement_sources','voucher_type'),
   ('public','subscription_events','request_id'));                                                 -- 0 rows
select id from storage.buckets where id = 'subscription-receipts';                                  -- 0 rows
select indexname from pg_indexes where schemaname = 'public' and indexname = 'stock_moves_source_idx';   -- 1 row (file 14 replaces it)

-- P3 orphan parties (plan L1): file 2's guard aborts on any; count them first. Expected 0 / 0.
select 'journal_lines' as what, count(*) from public.journal_lines l
 where l.party_type in ('supplier', 'employee')
    or (l.party_type = 'customer' and not exists (select 1 from public.customers c where c.company_id = l.company_id and c.id = l.party_id))
union all
select 'vouchers', count(*) from public.vouchers v
 where v.party_type in ('supplier', 'employee')
    or (v.party_type = 'customer' and not exists (select 1 from public.customers c where c.company_id = v.company_id and c.id = v.party_id));
-- Not 0: do NOT apply. The rows were made by direct API calls before suppliers and employees existed (the old gap). List them by company,
-- show the owner, and decide per company; the migration does not repair them.

-- P4 the share constraint has exactly 4 types today (files 3 and 9 make it 6: + purchase_order, payslip)
select pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'private.share_links'::regclass and conname = 'share_links_document_type_check';
                                                  -- sales_invoice, sales_return, customer_receipt, sales_quote (exactly 4)

-- P5 no overloads now, and none of the 55 new names exists yet
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows
select p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in (
   'admin_billing_overview',
   'admin_member_clear_pins',
   'admin_member_find',
   'admin_payment_method_upsert',
   'admin_plan_upsert',
   'admin_platform_settings_set',
   'admin_subscription_request_approve',
   'admin_subscription_request_reject',
   'admin_subscription_requests',
   'advance_cancel',
   'advance_create',
   'advance_installment_postpone',
   'attendance_import',
   'attendance_record',
   'department_upsert',
   'employee_component_set',
   'employee_salary_set',
   'employee_upsert',
   'hr_settings_set',
   'import_customers_apply',
   'import_customers_validate',
   'import_employees_apply',
   'import_employees_validate',
   'import_suppliers_apply',
   'import_suppliers_validate',
   'leave_type_upsert',
   'pay_component_upsert',
   'payroll_line_adjust',
   'payroll_run_approve',
   'payroll_run_cancel',
   'payroll_run_correct',
   'payroll_run_create',
   'payroll_run_pay',
   'payroll_run_recalculate',
   'purchase_invoice_cancel',
   'purchase_invoice_post',
   'purchase_invoice_save_draft',
   'purchase_order_close',
   'purchase_order_from_shortages',
   'purchase_order_save',
   'purchase_return_post',
   'report_advances',
   'report_ap_aging',
   'report_attendance',
   'report_leave_balances',
   'report_payroll_summary',
   'report_purchases_summary',
   'subscription_overview',
   'subscription_request_submit',
   'supplier_deactivate',
   'supplier_opening_set',
   'supplier_opening_undo',
   'supplier_payment_post',
   'supplier_statement',
   'supplier_upsert');                                                                                       -- 0 rows

-- P6 row counts and sizes for the lock estimate below
select c.relname, c.reltuples::bigint as est_rows, pg_size_pretty(pg_total_relation_size(c.oid)) as total_size
  from pg_class c where c.oid in ('public.vouchers'::regclass, 'public.stock_moves'::regclass, 'public.sales_invoices'::regclass,
                                   'public.journal_lines'::regclass, 'private.share_links'::regclass, 'public.subscription_events'::regclass);

-- P7 baselines to compare after: anon may execute only public_document_view; RLS forced on every public table
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- only public_document_view
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- save

-- P8 nothing long-running that the locks would wait on
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows

-- P9 who runs the blocks
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');   -- postgres, false, 17.x
select has_table_privilege('storage.buckets', 'INSERT');                                           -- true (file 11 inserts the bucket)
```

**Lock time (P6).** Most files create new tables or replace functions: no wait for the merchants. Four places hold locks on busy tables:

| file | statement | lock | cost |
|---|---|---|---|
| 2 | the guard (P3 query) | none beyond reads | one scan of `journal_lines` and `vouchers` |
| 6 | `vouchers add column discount_amount ... default 0 check (...)` and `add constraint vouchers_discount_payment_check` | `ACCESS EXCLUSIVE` on `vouchers` | no rewrite (constant default); each check validates with one scan: two scans |
| 14 | `create index sales_invoices_posted_idx`, `create index stock_moves_source_cov_idx`, drop/rename | `SHARE` (reads go on, writes wait) on each table during its build; `ACCESS EXCLUSIVE` on `stock_moves` only for drop + rename until commit | 1,031,100 moves built in about 1 s locally (task-13 report) |
| 3, 9 | replace `share_links_document_type_check` | `ACCESS EXCLUSIVE` on `private.share_links` | small table |

Rule of thumb (not measured on production): under one million `stock_moves` and `vouchers` rows, seconds in total; at ten million, tens
of seconds with sales and receipts waiting. If `stock_moves` is over about 1 GB, stop and ask (file 14 cannot build `concurrently` inside
the block). A writer that waits longer than the app's timeout fails and retries; none loses data. The till keeps selling offline.

## 2. The apply (staging method)

Same transport as `docs/ops/apply-t004-migrations.md` §2 (staging schema `mizan_stage`, encoded parts, one `do $mzapply$` block per file).

1. Staging table: `drop schema if exists mizan_stage cascade; create schema mizan_stage; revoke all on schema mizan_stage from public, anon,
   authenticated; create table mizan_stage.chunks (file text not null, part int not null, body text not null, primary key (file, part));`
2. Generate the parts on a machine with the repo, at the commit being applied, from a scratch directory that holds **only the 14 files**:
   ```
   mkdir -p /tmp/t005mig && cp supabase/migrations/2027012000000*.sql supabase/migrations/2027012000001[0-4]*.sql /tmp/t005mig/
   python3 scripts/ops/stage-migrations.py --glob '/tmp/t005mig/*.sql' --prev 20270113000024 --out /tmp/stage-t005
   python3 scripts/ops/stage-migrations.py --self-check
   ```
   Expect 14 lines and `total parts 301`; each `enc_md5` equal to the table above.
3. Insert every part (`insert.<version>.<NNN>.sql`); compare the returned md5 and length with `manifest.json` `part_md5` / `part_len`; insert a
   differing part again. Never leave the raw migration text next to the insert files for a copying agent (the incident lesson): give it the
   insert files only, and use a capable model.
4. `verify.sql`: 14 rows, `parts` and `enc_md5` equal to the table above.
5. Run each `block.<version>.sql` **in order, each as its own execution**. If block N fails, stop: production stays at N-1. Fix what the
   message names (re-stage the file if the md5 failed; for file 2, the P3 orphans) and run block N again.
6. §3. If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 3. After the apply (read-only)

```sql
-- A1 ledger
select version from supabase_migrations.schema_migrations where version > '20270113000024' order by 1;   -- 14 rows, 000001..000014

-- A2 the new tables exist with RLS forced (no new row in the P7 list)
select relname from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and not (relrowsecurity and relforcerowsecurity);  -- = P7
select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relkind = 'r' and c.relname in ('suppliers', 'purchase_invoices', 'employees', 'payroll_runs',
   'subscription_requests', 'company_credit_movements');                                           -- 6
select has_table_privilege('anon', 'public.employees', 'SELECT'), has_table_privilege('anon', 'public.payroll_lines', 'SELECT');   -- f, f

-- A3 the share constraint has 6 types
select pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'private.share_links'::regclass and conname = 'share_links_document_type_check';
                         -- sales_invoice, sales_return, customer_receipt, sales_quote, purchase_order, payslip

-- A4 functions: 55 new public names, one row each, definer with search_path, authenticated yes / anon no
select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in (
   'admin_billing_overview',
   'admin_member_clear_pins',
   'admin_member_find',
   'admin_payment_method_upsert',
   'admin_plan_upsert',
   'admin_platform_settings_set',
   'admin_subscription_request_approve',
   'admin_subscription_request_reject',
   'admin_subscription_requests',
   'advance_cancel',
   'advance_create',
   'advance_installment_postpone',
   'attendance_import',
   'attendance_record',
   'department_upsert',
   'employee_component_set',
   'employee_salary_set',
   'employee_upsert',
   'hr_settings_set',
   'import_customers_apply',
   'import_customers_validate',
   'import_employees_apply',
   'import_employees_validate',
   'import_suppliers_apply',
   'import_suppliers_validate',
   'leave_type_upsert',
   'pay_component_upsert',
   'payroll_line_adjust',
   'payroll_run_approve',
   'payroll_run_cancel',
   'payroll_run_correct',
   'payroll_run_create',
   'payroll_run_pay',
   'payroll_run_recalculate',
   'purchase_invoice_cancel',
   'purchase_invoice_post',
   'purchase_invoice_save_draft',
   'purchase_order_close',
   'purchase_order_from_shortages',
   'purchase_order_save',
   'purchase_return_post',
   'report_advances',
   'report_ap_aging',
   'report_attendance',
   'report_leave_balances',
   'report_payroll_summary',
   'report_purchases_summary',
   'subscription_overview',
   'subscription_request_submit',
   'supplier_deactivate',
   'supplier_opening_set',
   'supplier_opening_undo',
   'supplier_payment_post',
   'supplier_statement',
   'supplier_upsert');                                                                                       -- 55
select p.proname, count(*) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
 group by p.pronamespace, p.proname having count(*) > 1;                                           -- 0 rows
select p.proname from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.prosecdef
   and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%');               -- 0 rows
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = P7: only public_document_view

-- A5 two-step for platform admins (file 13): as postgres in the SQL editor auth.jwt() is empty, so the admin check refuses
select private.is_platform_admin();                                                                -- false

-- A6 storage
select id, public, file_size_limit, allowed_mime_types from storage.buckets where id = 'subscription-receipts';
                                                                   -- false, 5242880, {image/jpeg,image/png,image/webp,application/pdf}
select policyname, cmd from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'subscription_receipts%';
                                                                   -- insert + select; no update or delete

-- A7 columns and indexes
select table_name, column_name from information_schema.columns
 where (table_schema, table_name, column_name) in (('public','vouchers','discount_amount'), ('private','settlement_sources','voucher_type'),
   ('public','subscription_events','request_id'));                                                 -- 3 rows
select indexname, indexdef from pg_indexes where schemaname = 'public'
   and indexname in ('sales_invoices_posted_idx', 'purchase_invoices_created_idx', 'stock_moves_source_idx');
                                     -- 3 rows; stock_moves_source_idx now has INCLUDE (move_type, item_id, id)

-- A8 backfills of file 7 (one hr_settings row per company, idempotent)
select count(*) filter (where s.company_id is null) from public.companies c left join public.hr_settings s on s.company_id = c.id;   -- 0
```

Then: Supabase advisors (security, performance) on production; any new finding goes to the owner before the deploy is announced.

## 4. Known limits (tell the owner before the apply)

- Two-step is binding in the database for **platform admins only**; for members it is the app's gate (`docs/ops/security.md` §1).
- The perf gate ran on the local harness (PG16) and in the manual CI workflow, never on production data.
- No file has a down migration; what to do if something goes wrong after the apply is `docs/ops/rollback.md`.

## 5. Cleanup

The owner drops the staging schema in the SQL editor: `drop schema mizan_stage cascade;`
