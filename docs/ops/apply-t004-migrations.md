# Applying the T004 migrations to production (two batches)

Owner/controller runbook for the T004 (sales and POS) release. Nothing here is run by CI. Every check below is read-only; the apply itself is
the project's staging method (§2), the same one as `docs/ops/apply-t003-migrations.md` §2 (the CLI's `db push` is not used).

| batch | files | released with | production before | production after |
|---|---|---|---|---|
| 1 | `20261219000001`, `20270112000001` … `20270112000007` (8 files) | PR #21 | `20261218000012` | `20270112000007` |
| 2 | `20270113000001` … `20270113000015` (15 files) | PR #28 | `20270112000007` | `20270113000015` |

## 0. Order, and when

1. CI fully green on the final commit of the PR (db, db-upgrade, types-drift, e2e, bundle-size).
2. Apply the migrations **in order, one transaction per file** (§2), with the checks of §1 before and §3 after.
3. Merge the PR. The merge triggers the Vercel deploy. **Never merge before the last file of the batch is applied**: the new app calls RPCs and
   tables that exist only after it.

Run in a quiet hour. Every block sets `set local lock_timeout = '5s'`; a block that meets a long transaction stops, nothing of that file stays,
and the same block is simply run again. Take a dump of `public`, `audit` and `private` (`supabase db dump --data-only`, read-only) before the
first block of each batch.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

### Batch 1 (`20261219000001`, `20270112000001…000007`)

Stage with `python3 scripts/ops/stage-migrations.py --glob 'supabase/migrations/202[67]1[12]*.sql' --prev 20261218000012 --out /tmp/stage`;
the glob must pick exactly those 8 files (181 parts at the default limit when the batch was released).

```sql
-- P1 ledger: exactly the T003 head, none of the 8 present
select max(version) from supabase_migrations.schema_migrations;                       -- = '20261218000012'
select version from supabase_migrations.schema_migrations
 where version in ('20261219000001','20270112000001','20270112000002','20270112000003',
                   '20270112000004','20270112000005','20270112000006','20270112000007');  -- 0 rows

-- P2 no name collisions
select to_regclass(x) from unnest(array['public.customers','public.customer_branches','public.sales_invoices','public.document_payments',
  'public.sales_returns','public.pos_shifts','public.sync_issues','public.stock_vouchers','public.sales_invoice_open','private.share_links']) x;  -- all null
select table_name, column_name from information_schema.columns
 where (table_name, column_name) in (('company_members','pos_pin_hash'),('vouchers','request_hash'),('stock_transfers','doc_date'),
                                     ('stock_adjustments','doc_date'),('stock_transfers','receive_date'));               -- 0 rows

-- P3 role, extensions, storage (who will run the blocks)
select current_user, (select rolsuper from pg_roles where rolname = current_user);   -- postgres, false
select extname, n.nspname from pg_extension e join pg_namespace n on n.oid = e.extnamespace where extname in ('pgcrypto','pg_trgm');  -- both in extensions
select has_table_privilege('storage.buckets', 'INSERT'), (select count(*) from storage.buckets where id = 'payment-attachments');   -- true, 0
select policyname from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'payment_attachments%';   -- 0 rows

-- P4 data the constraints and backfills of 20261219000001 meet
select count(*) from public.stock_moves where move_type not in ('purchase_receipt','purchase_return','sale','sale_return','transfer_out','transfer_in',
  'count_adjust','opening','write_off','opening_reversal','write_off_reversal');                                       -- 0
select count(*) from public.stock_transfers where (received_at is not null and sent_at is null) or received_at < sent_at;   -- 0
select count(*), pg_size_pretty(pg_total_relation_size('public.stock_moves')) from public.stock_moves;               -- size of the index build

-- P5 every company has its default price list and the mappings sales posts through
select c.id, c.name,
       exists (select 1 from public.price_lists l where l.company_id = c.id and l.is_default) as default_list,
       array(select k from unnest(array['ar','sales','sales_returns','sales_discount','cogs','inventory','tax_output','cash','cash_over_short','fx_gain','fx_loss','rounding']) k
              where not exists (select 1 from public.account_mappings m where m.company_id = c.id and m.key = k)) as missing_keys
  from public.companies c order by c.created_at;                                                                     -- default_list true, missing_keys {}

-- P6 branches the POS cannot open a shift in (no active SDG cash box) and terminals
select b.company_id, b.id, b.name_ar from public.branches b
 where not exists (select 1 from public.cash_accounts x where x.company_id = b.company_id and x.branch_id = b.id
                     and x.kind = 'cash' and x.currency = 'SDG' and x.is_active);                                    -- informational
select company_id, code, status from public.pos_terminals order by company_id, code;                                  -- informational

-- P7 T002-era customer parties that T004 will not see (S9)
select 'journal_lines' src, l.company_id, l.party_id, sum(l.debit - l.credit) bal, count(*) n
  from public.journal_lines l where l.party_type = 'customer' group by 1,2,3
union all
select 'vouchers', v.company_id, v.party_id, sum(v.amount), count(*) from public.vouchers v where v.party_type = 'customer' group by 1,2,3;
                                                                                                                      -- expected 0 rows; else map them first

-- P8 nothing long-running that the ACCESS EXCLUSIVE locks would wait on
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                                    -- 0 rows
```

### Batch 2 (`20270113000001…000015`)

```sql
-- P1 ledger: production is at the T004 head; none of the 15 is present
select max(version) from supabase_migrations.schema_migrations;                                   -- '20270112000007'
select version from supabase_migrations.schema_migrations where version like '20270113%';         -- 0 rows

-- P2 no name collisions
select to_regclass('public.customer_openings'), to_regclass('public.customer_opening_lines'),
       to_regclass('private.settlement_customer_debits');                                          -- null, null, null
select p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
  ('member_change_pin','member_clear_pin','my_pin_status','terminal_reinstate','member_invites','member_invite_reissue',
   'member_invite_cancel','member_reactivate','pos_quick_buttons_set','customer_opening_set','customer_opening_undo');  -- 0 rows
select tgname from pg_trigger where tgname in ('vouchers_named_debit_guard','journal_entries_named_debit_guard',
  'audit_customer_openings','audit_customer_opening_lines');                                       -- 0 rows
select document_type, relation, party_type from private.settlement_sources order by 1;           -- no 'customer_debit'

-- P3 who runs the blocks
select current_user, (select rolsuper from pg_roles where rolname = current_user), current_setting('server_version');  -- postgres, false, 17.x

-- P4 the constraint 000012 drops BY NAME
select conname, pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'public.sync_issues'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%resolution%';
-- exactly one row about the values: sync_issues_resolution_check  CHECK (resolution = ANY (ARRAY['retry','discard','attached','reviewed']))
-- (+ sync_issues_resolution_note_check); and NO sync_issues_superseded_ck

-- P5 POS state (gate of 000012 / O41 and of 000002)
select (select count(*) from public.pos_terminals) terminals,
       (select count(*) from public.pos_shifts where status = 'open') open_shifts,
       (select count(*) from public.sync_issues where status = 'open') open_issues,
       (select count(*) from public.sales_invoices where origin = 'pos') pos_invoices;            -- 0, 0, 0, 0
-- if not all 0: list them and stop before 000012
select s.id, s.terminal_id, s.cashier_member_id, s.status from public.pos_shifts s where s.status = 'open';
select i.id, i.kind, i.doc_type, i.error_code, i.uploader_member_id from public.sync_issues i where i.status = 'open';

-- P6 negative stock (000001 / O37)
select c.id, c.name, c.settings ? 'allow_negative_stock' as has_key, c.settings -> 'allow_negative_stock' as val
  from public.companies c order by c.created_at;                       -- trial company: has_key false → becomes false (strict)
select c.name company, w.code wh, i.code item, i.name_ar, sb.batch_id, sb.qty
  from public.stock_balances sb
  join public.companies c on c.id = sb.company_id
  join public.warehouses w on w.id = sb.warehouse_id
  join public.items i on i.id = sb.item_id
 where sb.qty < 0;                                                     -- the known -1 item; owner decision 1

-- P7 non-invoice customer debits (000011 O39 changes automatic receipts only when any exist)
select l.company_id, l.party_id, e.source_type, count(*) n, sum(l.debit) debit
  from public.journal_lines l join public.journal_entries e on e.company_id = l.company_id and e.id = l.entry_id
 where l.party_type = 'customer' and l.debit > 0 and e.status = 'posted' and e.source_type not in ('sales_invoice', 'reversal')
 group by 1, 2, 3;                                                     -- expected 0 rows

-- P8 customer-opening prerequisites (000005) — informational
select c.id, c.name,
       exists (select 1 from public.account_mappings m where m.company_id = c.id and m.branch_id is null and m.key = 'opening_balance') ob_map,
       exists (select 1 from public.account_mappings m where m.company_id = c.id and m.branch_id is null and m.key = 'ar') ar_map,
       exists (select 1 from public.fiscal_years f where f.company_id = c.id and current_date between f.start_date and f.end_date) fiscal_year
  from public.companies c;                                             -- true, true, true

-- P9 PINs (000007 first-set only; 000013 no self-clear) — informational
select role, count(*) members, count(*) filter (where pin_hash is not null) approval_pins,
       count(*) filter (where pos_pin_hash is not null) pos_pins
  from public.company_members group by role order by role;

-- P10 anon baseline (compare after)
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- save the list

-- P11 nothing long-running that the locks would wait on
select pid, usename, state, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and xact_start < now() - interval '30 seconds';                -- 0 rows
```

If P5 is not all 0: list the open shifts and issues (the two queries under it) and stop before `20270113000012`. P6 decides the negative-stock
behaviour of `20270113000001` (owner decision: a company with no `allow_negative_stock` key becomes strict).

## 2. The apply (staging method)

Same transport as `docs/ops/apply-t003-migrations.md` §2 (staging table, encoded parts, one `do $mzapply$` block per file). For batch 2:

1. Staging table (inert, no grants to the API roles):
   ```sql
   drop schema if exists mizan_stage cascade;
   create schema mizan_stage;
   revoke all on schema mizan_stage from public, anon, authenticated;
   create table mizan_stage.chunks (file text not null, part int not null, body text not null, primary key (file, part));
   ```
2. Generate the parts and blocks on a machine with the repo, at the commit being applied (the glob must pick exactly the 15 files):
   ```
   python3 scripts/ops/stage-migrations.py --glob 'supabase/migrations/20270113*.sql' --prev 20270112000007 --out /tmp/stage
   python3 scripts/ops/stage-migrations.py --self-check
   ```
   It writes `insert.<version>.<NNN>.sql` (paste-ready), `block.<version>.sql`, `verify.sql` and `manifest.json`. A part never ends inside an
   `update`/`delete` whose `where` is in the next part, and never holds a statement-level `revoke`/`grant` together with DML or a row lock
   (`for update`, `for no key update`, `for share`, `for key share`): the SQL tool's confirmation layer cancels such inserts. Do not cut parts
   by hand. If a part is still cancelled, re-cut with a smaller `--limit` (e.g. `--limit 2400`) with the owner's approval and stage again.
3. Insert every part into `mizan_stage.chunks` (each `insert.*.sql`; repeating one is harmless). Compare the returned md5 and length with
   `manifest.json` `part_md5` / `part_len`; a part that differs is inserted again.
4. Run the generated `verify.sql` (read-only): one row per file, `parts` and `enc_md5` must equal that file's entry in `manifest.json`:
   ```sql
   select file, count(*) as parts, md5(string_agg(body, '' order by part)) as enc_md5
     from mizan_stage.chunks group by file order by file;        -- 15 rows, equal to the manifest
   ```
5. Run each `block.<version>.sql` **in order, each as its own execution**. A block checks the md5 of the restored text and that production is at
   the expected previous version, executes the file and records the version. If block N fails, stop: production stays at N-1; fix what the
   message names (re-stage the file if the md5 failed) and run block N again. A block for an earlier version refuses, so nothing is undone.
6. Verify (§3). If a new RPC answers PGRST202, run `notify pgrst, 'reload schema';` (harmless).
7. Merge the PR (Vercel deploys), smoke-test (below), then the owner drops the staging schema (§5).

Batch 1 is applied the same way with its own glob and `--prev 20261218000012`.

## 3. After the apply (read-only)

### Batch 1
```sql
-- A1 ledger
select version from supabase_migrations.schema_migrations where version > '20261218000012' order by 1;   -- the 8 versions, in order

-- A2 backfills
select c.id, (select count(*) from public.customers x where x.company_id = c.id and x.is_cash_customer) cash_cust,
       (select count(*) from public.stock_voucher_reasons r where r.company_id = c.id) reasons
  from public.companies c;                                                                                -- 1 and 6 for every company
select b.id from public.branches b
 where exists (select 1 from public.warehouses x where x.branch_id = b.id and x.kind = 'normal' and x.is_active)
   and (select count(*) from public.warehouses d where d.branch_id = b.id and d.is_default_sales) <> 1;     -- 0 rows
select count(*) from public.stock_adjustments where posted_at is not null and doc_date is null;            -- 0
select count(*) from public.stock_transfers where sent_at is not null and doc_date is null;                -- 0

-- A3 RLS forced on every new public table
select relname, relrowsecurity, relforcerowsecurity from pg_class
 where relnamespace = 'public'::regnamespace and relkind = 'r' and relname in ('customers','customer_branches','sales_quotes','sales_quote_lines',
  'sales_invoices','sales_invoice_lines','sales_invoice_line_batches','document_payments','sales_returns','sales_return_lines','pos_shifts',
  'pos_cash_movements','pos_shift_refund_claims','pos_quick_buttons','sync_batches','sync_issues','stock_voucher_reasons','stock_vouchers',
  'stock_voucher_lines','stock_voucher_line_costs') and not (relrowsecurity and relforcerowsecurity);      -- 0 rows

-- A4 grants: anon executes public_document_view and nothing new; no definer function without search_path
select p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE');
                                                                                                          -- compare with the same query before: only + public_document_view
select p.proname from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.prosecdef
   and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%');                    -- 0 rows
select column_name from information_schema.column_privileges
 where table_schema = 'public' and table_name = 'company_members' and grantee = 'authenticated' and column_name like 'pos_pin%';  -- 0 rows
select has_table_privilege('anon', 'private.share_links', 'SELECT'), has_table_privilege('authenticated', 'private.share_links', 'SELECT');  -- false, false

-- A5 storage
select id, public, file_size_limit, allowed_mime_types from storage.buckets where id = 'payment-attachments';   -- public = false, 5242880
select policyname, cmd, roles from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'payment_attachments%';  -- insert + select, {authenticated}

-- A6 permissions and rate rules
select role_code, permission from public.role_permissions where permission in ('inventory.voucher','inventory.voucher.post','sales.return.approve') order by 1,2;
select scope from private.rate_limit_rules where scope in ('rpc:pos_pin_set','rpc:pos_sync','rpc:pos_bootstrap','rpc:public_document_view');  -- 4 rows

-- A7 performance probe (as the owner through the app, or timing the query plan): the dashboard and aging must stay far below 15 s
select count(*) customers from public.customers;   -- watch growth (S6)
-- After 20270113000018 (S6, follow-up batch): time the company-wide open items once per large company (read-only, as postgres in the SQL editor).
-- Reference on the local harness: 4,000 customers / 160,000 customer lines about 0.9 s (best of 3), the dashboard about 1 s; before S6 the same
-- data took 3 s with fresh statistics and 29 s with the statistics a bulk load leaves behind. Over 5 s: run `analyze` on journal_entries,
-- journal_lines, sales_invoices, vouchers and voucher_allocations, and time again before anything else.
--   explain (analyze, buffers) select count(*) from private.customer_open_items('<company uuid>', null, null);
```

Smoke test as owner (batch 1): home dashboard; one back-office sale (cash); one receipt; one share link in a private window; one POS terminal
(open shift, sell, sync, close); then `audit.log` and `public.sync_issues` for unexpected rows.

### Batch 2 (before the merge)
```sql
-- A1 ledger
select version from supabase_migrations.schema_migrations where version like '20270113%' order by 1;   -- 15 rows, 000001..000015

-- A2 backfill (O37)
select count(*) from public.companies where not (settings ? 'allow_negative_stock');               -- 0
select id, name, settings -> 'allow_negative_stock' from public.companies;                         -- trial company: false (unless P6 showed a key)

-- A3 new tables: RLS forced, grants, policies, audit
select relname, relrowsecurity, relforcerowsecurity from pg_class
 where relnamespace = 'public'::regnamespace and relname in ('customer_openings', 'customer_opening_lines');   -- t, t for both
select t, has_table_privilege('anon', t, 'SELECT') anon_sel, has_table_privilege('authenticated', t, 'SELECT') auth_sel,
       has_table_privilege('authenticated', t, 'INSERT') auth_ins, has_table_privilege('authenticated', t, 'UPDATE') auth_upd
  from unnest(array['public.customer_openings', 'public.customer_opening_lines']) t;              -- f, t, f, f
select has_table_privilege('authenticated', 'private.settlement_customer_debits', 'SELECT'),
       has_table_privilege('anon', 'private.settlement_customer_debits', 'SELECT');               -- f, f
select tgname, tgrelid::regclass from pg_trigger
 where tgname in ('vouchers_named_debit_guard', 'journal_entries_named_debit_guard', 'audit_customer_openings', 'audit_customer_opening_lines');  -- 4 rows

-- A4 functions: anon unchanged; definer + search_path kept on every new or redefined function
select p.proname from pg_proc p
 where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'EXECUTE') order by 1;   -- = P10
select p.pronamespace::regnamespace, p.proname, pg_get_function_identity_arguments(p.oid) args, p.prosecdef, p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') auth, has_function_privilege('anon', p.oid, 'EXECUTE') anon
  from pg_proc p
 where p.proname in ('onboarding_create_company','apply_stock_move','allocate_fefo','pos_doc_apply','pos_doc_sync','pos_shift_apply',
   'pos_shift_close','sync_issue_resolve','branch_upsert','company_update_settings','customer_open_items','customer_opening_result',
   'customer_opening_set','customer_opening_undo','pos_quick_buttons_set','member_set_pin','member_change_pin','member_clear_pin',
   'member_clear_pos_pin','my_pin_status','terminal_register','terminal_reinstate','member_invites','member_invite_reissue',
   'member_invite_cancel','member_reactivate','customer_receipt_post','report_ar_aging','customer_receipt_result','public_document_view')
 order by 1, 2;
-- every row: prosecdef t, proconfig contains search_path= (report_ar_aging also statement_timeout=15s);
-- public ones auth t / anon f except public_document_view (auth f, anon t); private ones auth f / anon f; ONE row per name (no overload)
select p.proname from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace) and p.prosecdef
   and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%');             -- 0 rows

-- A5 sync_issues constraints (000012)
select conname, pg_get_constraintdef(oid) from pg_constraint
 where conrelid = 'public.sync_issues'::regclass and conname in ('sync_issues_resolution_check', 'sync_issues_superseded_ck');   -- 2 rows, 'superseded' included

-- A6 registry and rate rule
select * from private.settlement_sources where document_type = 'customer_debit';                 -- 1 row, private.settlement_customer_debits, customer
select scope, key_type, max_hits, window_seconds from private.rate_limit_rules where scope = 'rpc:member_change_pin';   -- 1 row: user, 5, 3600

-- A7 nothing written by the apply but the backfill
select count(*) from public.customer_openings;                                                      -- 0
select count(*) from audit.log where occurred_at > now() - interval '1 hour' and table_name <> 'companies';   -- ~0 (only the companies backfill)
```

Smoke test as owner (batch 2): home; POS (register the device, approve, set the POS PIN, open, sell one, hand over); a sale of an item with
negative stock is refused and the way back; a customer with an opening balance; a receipt naming that opening, its share link in a private
window, then revoke it; `settings/company` (templates, receipt width); `settings/audit`; afterwards `public.sync_issues` and `audit.log`.

## 4. What happened in the real release (batch 2)

- Pre-checks all passed: production at `20270112000007`; 0 terminals, 0 open shifts, 0 open sync issues, 0 POS invoices; the company's
  `allow_negative_stock` was already false; 0 negative balances.
- One staging part (`20270113000003` part 2) was cancelled every time by the SQL tool's confirmation layer: its text ran from inside a plpgsql
  function body through `select ... for no key update;`, an `update public.branches ... where ...` and `revoke`/`grant` statements. Re-cutting that
  file with `--limit 2400` (with the owner's approval) got it through. The script now keeps `revoke`/`grant` apart from DML and row locks, so
  the default limit works (file 000003 stages as 3 parts).
- Post-checks passed: 15 rows in the ledger; the 11 new RPCs present; `customer_openings` and `customer_opening_lines` with RLS enabled and forced;
  anon executes only `public_document_view` (nothing new); `private.settlement_sources` includes `customer_debit`.

## 5. Cleanup the owner still has to do

Drop the staging schema in the Supabase SQL editor (the SQL tool's confirmation layer refuses it from the agent):

```sql
drop schema mizan_stage cascade;
```
