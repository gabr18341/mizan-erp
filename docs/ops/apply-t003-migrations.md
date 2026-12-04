# Applying the T003 migrations (20261218000001 … 20261218000012) to production

Owner/controller runbook for the one deploy that brings the inventory branch's twelve migrations to the hosted project. Nothing here is run
by CI. **Order: migrations first, then merge and deploy the app** (the new shell reads `my_effective_permissions`, which exists only from 12
on; the OLD app keeps working at every step, see §2.6). Every check below is read-only; the apply itself is the project's staging method
described in §2 (the CLI's `db push` is not used).

## 0. When

- A quiet hour, nobody saving documents. **Every** migration block sets `set local lock_timeout = '5s'` in its wrapper (§2.4; 02, 05 and 12
  also set it themselves): a block that meets a long transaction stops after 5 seconds, nothing of that file stays (one transaction per
  file), and the same block is simply run again later (§2.6).
- The repo's harness is green on the commit being applied (`run-db.sh`, `run-upgrade.sh`, `run-guards.sh`), and the PR's CI is green.

## 1. Before the apply (read-only)

```sql
-- 1. where production is: 26 rows, newest 20261217000001, nothing of this branch
select count(*), max(version) from supabase_migrations.schema_migrations;                          -- 26, 20261217000001
select version from supabase_migrations.schema_migrations where version >= '20261218';            -- 0 rows

-- 2. no partial earlier apply: no object of 01..12 exists yet (a partial state would make the guards / backfills meet the unexpected)
select to_regclass('public.units'), to_regclass('public.items'), to_regclass('public.stock_moves'), to_regclass('public.item_costs'),
       to_regclass('public.stock_transfers'), to_regclass('public.stock_counts'), to_regclass('public.stock_adjustments'),
       to_regclass('public.import_jobs'), to_regclass('mizan_stage.chunks');                     -- all null
select count(*) from pg_attribute where attrelid = 'public.accounts'::regclass
   and attname in ('is_control', 'is_cost_sensitive') and not attisdropped;                        -- 0
select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private')
   and p.proname in ('my_effective_permissions', 'stock_transfer_destinations', 'qty_fraction_check', 'unit_upsert', 'item_upsert',
                     'item_prices_bulk_update', 'import_items_rows', 'opening_stock_rows', 'stock_transfer_save_draft', 'stock_transfer_receive',
                     'stock_count_record', 'stock_adjustment_save_draft', 'apply_stock_move', 'lock_items', 'trim_ws', 'approval_request_v2');  -- 0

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
 order by p.oid::regprocedure::text collate "C";                                                                           -- 28 rows, compare with the table below

-- 4. the inputs of the GUARDs of 02 (T003-CA) and 05 (T003-CC); every query returns 0 rows on production today
-- 4a. no party / cost key re-mapped away from its own system account (company or branch level)
select m.company_id, m.branch_id, m.key, a.code, a.system_key
  from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
 where m.key in ('ar', 'ap', 'inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust')
   and a.system_key is distinct from m.key;                                                       -- 0 rows
-- 4b. no OTHER key (company or branch level) mapped onto an account that a party / cost key targets (both directions of the guards)
select t.company_id, t.key as target_key, o.key as other_key, o.branch_id, a.code
  from public.account_mappings t
  join public.account_mappings o on o.company_id = t.company_id and o.account_id = t.account_id and o.key <> t.key
  join public.accounts a on a.company_id = t.company_id and a.id = t.account_id
 where t.key in ('ar', 'ap', 'inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust');   -- 0 rows
-- 4c. no tax row on those accounts
select x.company_id, x.id as tax_id, t.key, a.code
  from public.taxes x
  join public.account_mappings t on t.company_id = x.company_id and t.account_id in (x.account_in, x.account_out)
  join public.accounts a on a.company_id = t.company_id and a.id = t.account_id
 where t.key in ('ar', 'ap', 'inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust');   -- 0 rows
-- 4d. eyeball: the targets have the type and side the guards require (activity "other": 1131 ar, 2111 ap, 1141 inventory, 1142
--     goods_in_transit, 5111 cogs, 5113 inventory_loss, 5114 inventory_adjust; asset/debit, liability/credit, expense/debit; leaves, active)
select a.company_id, a.code, m.key, a.type, a.normal_balance, a.is_group, a.is_active
  from public.account_mappings m join public.accounts a on a.company_id = m.company_id and a.id = m.account_id
 where m.key in ('ar', 'ap', 'inventory', 'cogs', 'goods_in_transit', 'inventory_loss', 'inventory_adjust') order by 1, 3;
-- 4e. the legacy approval_request is the body Task AP pinned (08 replaces verify_approval next to it, never approval_request)
select md5(p.prosrc) from pg_proc p where p.oid = 'public.approval_request(uuid,uuid,text,text)'::regprocedure;
                                                                                                  -- 295c46577c5932c477e51d9ae1635318

-- 5. the companies, and no long-running transaction that could hit the 5 s lock timeout
select id, activity_type, status from public.companies;
select pid, state, xact_start, now() - xact_start as age, left(query, 80) from pg_stat_activity
 where datname = current_database() and state <> 'idle' and pid <> pg_backend_pid() order by xact_start;   -- none older than a few seconds
-- 6. the signature baseline (the operator has no repo file): ONE ROW PER FUNCTION of public and private with its schema, name, identity
--     arguments, result type, security mode and the md5 of its stored body. SAVE this result: §3 runs the same query again, and every row
--     present here must come back with the same schema, name, identity arguments, result and security mode (only 27 of the 28 functions of
--     check 3 change their src_md5, and new rows appear; the one exception is private.verify_approval, see §3; any other changed or missing
--     identity is a broken signature). Expected here on production today: 82 rows
select n.nspname as schema, p.proname as name, pg_get_function_identity_arguments(p.oid) as identity_args,
       pg_get_function_result(p.oid) as result, p.prosecdef as security_definer, md5(p.prosrc) as src_md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private') and p.prokind in ('f', 'p')
   and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
 order by n.nspname collate "C", p.proname collate "C", pg_get_function_identity_arguments(p.oid) collate "C";
-- 7. cost visibility: no company has REVOKED inventory.cost.view from a role. After 05 a role without it no longer sees journal
--    entries on the cost accounts (5111, 1141 ...) in its journals and reports. Expected: 0 rows
select company_id, role_code, permission, granted, updated_at from public.company_role_overrides
 where permission = 'inventory.cost.view' and granted = false order by company_id, role_code;     -- 0 rows
```

If check 7 returns a row for `owner`, `accountant`, `external_accountant` or `branch_manager`: **stop and ask the owner** before block 05 (blocks
01..04 may be applied first; 05 waits). Those members would lose sight of every cost-bearing journal entry and of the totals that
include them after 05 (the old app would show them refused answers in the trial balance and the ledgers once any entry exists on a cost
account); the owner has to know it first. The owner decides: put the permission back for that role (the owner's role-permissions screen), or accept the restriction.
Rows for `cashier` or `storekeeper` (which do not hold the permission by default and have no accounting read) are only noted.


**Expected values for check 3** (`src_md5` = md5 of the stored body, independent of the server version; `def_md5` = md5 of
`pg_get_functiondef`, computed on PostgreSQL 16.15: on production's PostgreSQL 17 the reconstructed text may differ in layout, so a
`def_md5` difference with an equal `src_md5` is a version difference, not drift — then also compare `pg_get_function_arguments(oid)` and
`proconfig`). How they were produced (re-verified for the final fix wave at `afe68c6`, unchanged because main is unchanged): a database built by
the repo's harness from **only main's 26 migrations** (`git show origin/main:<file>` for every file of `git ls-tree origin/main
supabase/migrations`, each applied with `psql -1 -f`, PostgreSQL 16.15, shim of `/home/claude/dbharness`) plus one company onboarded with
activity `other`, then the query of check 3 on it: 28 rows, all 28 equal to the table. The list is exactly the set of main's functions that
`create or replace function` in 01..12 names (80 functions are defined by 01..12; 28 of them exist on main).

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

**Two transports.** Both end in the same `mizan_stage.chunks` table and the same one-`do`-block-per-file apply; only how the file text gets
there differs. The **primary method (2 to 4)** is what was actually run on production on 2026-12-04, for an operator who pastes SQL through
an LLM-driven or a manual SQL tool. The base64 method (§2B, after step 6) is the alternative for an operator who can script the transfer.

2. **Staging by encoded text, generated by the repo's script.** On a machine with the repo, at the commit being applied:
   ```
   python3 scripts/ops/stage-migrations.py --glob 'supabase/migrations/20261218*.sql' --prev 20261217000001 --out /tmp/stage
   python3 scripts/ops/stage-migrations.py --self-check      # optional: the encoder and the cut rule check themselves
   ```
   It writes, per file, `<version>.<NNN>.txt` (the parts), `insert.<version>.<NNN>.sql` (the paste-ready inserts), `block.<version>.sql`
   (the apply blocks of step 4), `verify.sql` and `manifest.json` (per part md5 and length, md5 of the encoded text, md5 of the file). The
   rules it applies:
   - **Encoding.** Every backslash and every character outside {printable ASCII, newline, the Arabic letters U+0600-U+06FF except the
     format characters U+0600-U+0605, U+061C, U+06DD and tatweel U+0640, and the punctuation `«»—–…·×→←“”‘’≤≥≠•`} is written as
     `@@MZU<HEX>@@` (upper-case hex of the code point, no padding). So the text holds no backslash, no invisible character, no CR and
     no tab, and the block restores them before the md5 check (this covers the raw no-break spaces, zero-width and format characters, BOM and
     U+2028 of 01, 11 and 12, which do not survive a paste).
   - **Parts** of at most **5500** characters, cut at line ends (after a space only inside one line longer than that).
   - **A part never ends inside an `update` / `delete` statement whose `where` is in the next part.** The SQL tool's confirmation layer
     cancels such an insert as a "modification without a condition" (it happened on 2026-12-04 for part 11 of 07 and of 09). The script moves
     the boundary back to the previous allowed line end (`moved_cuts` in the manifest says how often; for the current files 3, in 07, 09 and
     12) and its self-check proves the rule, including that `on update cascade`, `do update set`, `for update`, trigger events, comments and
     strings do not count. Do not shorten parts by hand: a hand cut may break the rule.
   - Every part is inserted with its own statement (`insert.<version>.<NNN>.sql`); the `$mzc$` tag cannot occur in a part (the script
     asserts it) and the part holds no backslash, so it sits safely between the tags. Several inserts may go into one execution; a lost
     answer is harmless to repeat:
     ```sql
     insert into mizan_stage.chunks(file, part, body) values ('<file name>', <n>, $mzc$<encoded part>$mzc$)
       on conflict (file, part) do update set body = excluded.body returning md5(body), length(body);
     ```
     **Compare each returned md5 (and length) with `manifest.json` `part_md5` / `part_len` of that part.** A part that differs is inserted again,
     nothing else is done. For the current files: 199 parts in all.
3. **Read-only check of the staged text, before ANY block runs** (`verify.sql`). One row per file; its part count and its md5 must equal
   `parts` and `enc_md5` of that file in `manifest.json` (the md5 of the ENCODED text; the md5 of the restored text is the repo md5 of the
   table below, checked inside the block):
   ```sql
   select file, count(*) as parts, md5(string_agg(body, '' order by part)) as enc_md5
     from mizan_stage.chunks group by file order by file;                                        -- 12 rows, equal to the manifest
   ```
   A file whose row differs is staged again (step 2), nothing else is done.
4. **One `do` block per migration, in order, each run as ITS OWN execution** (`block.<version>.sql`; one paste, one Run: the SQL editor
   runs a pasted batch as one implicit transaction, so two blocks pasted together would become one transaction). The script fills
   `<file>`, `<md5>` (the repo file md5, equal to the table below), `<prev>` (`--prev` for the first file, then the previous file's version),
   `<version>` and `<name>` (the file name after `<version>_` without `.sql`):
   ```sql
   do $mzapply$
   declare t text; r record; h text;
   begin
     set local lock_timeout = '5s';
     select string_agg(body, '' order by part) into t from mizan_stage.chunks where file = '<file>';
     if t is null then raise exception 'no staged text for <file>'; end if;
     for r in select distinct m[1] as hex from regexp_matches(t, '@@MZU([0-9A-F]+)@@', 'g') as m loop
       t := replace(t, '@@MZU' || r.hex || '@@', chr(('x' || lpad(r.hex, 8, '0'))::bit(32)::int));
     end loop;
     h := md5(t);
     if h <> '<md5>' then raise exception 'md5 mismatch for <file>: %', h; end if;
     if (select max(version) from supabase_migrations.schema_migrations) <> '<prev>' then
       raise exception 'expected previous version <prev>, found %', (select max(version) from supabase_migrations.schema_migrations);
     end if;
     execute t;
     insert into supabase_migrations.schema_migrations (version, name) values ('<version>', '<name>');
   end
   $mzapply$;
   ```
   The block sets `lock_timeout` 5 s, restores the placeholders, **raises unless the md5 of the restored text equals the repo file md5 and the
   previous version equals the expected one**, executes the file and records the version (version and name only, as the repo's harness and
   the earlier applies do; `statements` stays null). The wrapper holds no backslash, and no migration file contains `$mzapply$` (the script
   asserts it). The block is one transaction: a guard that fires (`T003-…`), the md5, the version check or the lock timeout leaves nothing
   of that file.

5. **Read-only verification** (§3), then the owner drops the staging schema in the SQL editor: `drop schema mizan_stage cascade;`.
6. **Abort and resume.** Each file is its own transaction. If block N fails, **stop**: production stays exactly at N−1 (its
   `schema_migrations` newest row says so). Read the message, fix what it names (or ask), and run block N again (if the md5 is what failed, stage that file again first, steps 2 and 3, or B1 and B2); the version check makes
   running an earlier block again harmless (it refuses), and nothing has to be undone. The **old live app keeps working at every
   intermediate state** (the signatures of every function it calls are unchanged, and the new objects are not called by it):
   - after 01 (catalog tables, units / price lists in onboarding), 03 (scale settings), 04 (stock engine; `company_update_settings` gains
     the owner-only `allow_negative_stock` key, other keys as before), 06, 07, 08 (`verify_approval` gains `p_context`; the old app calls
     only `approval_request`, unchanged), 09, 10, 11: nothing the old app does changes;
   - after 02 (control accounts): a manual journal line on 1131 / 1141 / 2111 is refused (`control_account`, shown by the old app as its
     generic error) and an accountant's re-mapping of ar / ap / inventory needs the owner after 02 (O7; the old app has no mapping screen);
     production has no such journals today;
   - after 05 (cost confidentiality): entries on cost-sensitive accounts are hidden from members without `inventory.cost.view`; production
     has none. By default owner, branch manager, accountant and external accountant hold the permission, so they still see everything;
     only a role whose permission the owner REVOKED by override would lose it, which is why pre-check 7 of §1 looks for such a row;
   - after 12: everything is in place. **Do not merge or deploy the new app before 12 is applied**: the new shell needs
     `my_effective_permissions` (from 12) and the new screens need 01..12.
   Onboarding during the apply is safe: each later file backfills what an earlier onboarding version did not set.


### 2B. Alternative transport: base64 (for an operator with scripting tools)

Correct and proven (used for the independent re-review), but a 6000-character base64 part is not reliably copyable by hand or through an
LLM-driven tool (one wrong character fails the md5, safely). Use it only where the parts can be moved by a script or a file upload.
It replaces steps 2 to 4 above; steps 1, 5 and 6 are the same. Its md5, size and block checks are the ones below.

**B1. Staging by base64** (R57). The SQL tool executes one statement batch at a time and has no file access on the server, and several
   migrations contain raw invisible characters (no-break space, zero-width and format characters, BOM, line separator, fillers) that do
   not survive a paste. So each migration file travels as plain ASCII: the **base64 of its exact bytes** (standard alphabet, no line
   wrapping; on a machine with the repo `base64 -w0 <file>`), cut into **parts of at most 6000 characters** at any offset (it is ASCII:
   no line or `;` rule), and every part is inserted as one row `(file, part, body)`, `part` counting from 1. The base64 string holds only
   `A-Z a-z 0-9 + / =`, so it sits safely in a plain single-quoted literal (no dollar tag, no placeholder, no escape of any kind).
   Several statements may go into one execution (a file's parts at least, 1.2 MB of base64 in 239 parts for all twelve). Per file, the
   inserts are safe to run again after a lost answer (the first statement clears the file's rows, and the upsert covers a re-sent part):
   ```sql
   delete from mizan_stage.chunks where file = '<file name>';
   insert into mizan_stage.chunks (file, part, body) values
     ('<file name>', 1, '<base64 part 1>'),
     ('<file name>', 2, '<base64 part 2>')
   on conflict (file, part) do update set body = excluded.body;
   ```
   Table of the sizes of the twelve files (bytes, base64 characters, parts) after the md5 table below. No file has a UTF-8 BOM, a CR
   or a NUL byte, and every file is valid UTF-8 (checked at `daffc14`), so `md5sum` of the file equals the md5 of the same text in
   PostgreSQL (`md5(text)` hashes the UTF-8 bytes of the text, and `convert_from(…, 'utf8')` restores them unchanged).
**B2. Read-only check of the staged text, before ANY block runs.** One row per staged file: its number of parts, its total base64 length
   and the md5 of the text the base64 restores. The md5 must equal the file's row of the md5 table below, the parts and the length the
   size table; a file whose row differs is staged again (B1), nothing else is done:
   ```sql
   select file, count(*) as parts, sum(length(body)) as b64_chars,
          md5(convert_from(decode(string_agg(body, '' order by part), 'base64'), 'utf8')) as text_md5
     from mizan_stage.chunks group by file order by file;                                        -- 12 rows, equal to the tables
   ```
**B3. One `do` block per migration, in order, each run as ITS OWN execution** (one paste, one Run; the SQL editor runs a pasted batch as
   one implicit transaction, so two blocks pasted together would become one transaction). The block, with `<file>`, `<md5>`, `<prev>`,
   `<version>` and `<name>` filled from the table below:
   ```sql
   do $mzapply$
   declare t text; m text;
   begin
     set local lock_timeout = '5s';
     select convert_from(decode(string_agg(body, '' order by part), 'base64'), 'utf8') into t
       from mizan_stage.chunks where file = '<file>';
     if md5(t) is distinct from '<md5>' then raise exception 'md5 mismatch for <file>: %', md5(t); end if;
     select max(version) into m from supabase_migrations.schema_migrations;
     if m is distinct from '<prev>' then raise exception 'expected previous version <prev>, found %', m; end if;
     execute t;
     insert into supabase_migrations.schema_migrations (version, name) values ('<version>', '<name>');
   end $mzapply$;
   ```
   `<prev>` is 20261217000001 for 01, then the previous file's version; `<name>` is the file name after `<version>_` without `.sql`.
   (`schema_migrations` is filled with version and name only, as the repo's harness and the earlier applies do; the `statements`
   column stays null.) The wrapper text holds no backslash at all, and no migration file contains the tag `$mzapply$` (checked by grep
   over all twelve). The block is one transaction: a guard that fires (`T003-…` message), the md5, the version check or the lock timeout
   leaves nothing of that file.


**What happened on 2026-12-04.** The apply was done with this method: 199 parts, 12 files applied one block each, production now at
`20261218000012` with 134 functions in `public` / `private`. Parts 11 of 07 and of 09 were first cancelled by the SQL tool's confirmation layer
(a part ended between an `update`/`delete` and its `where`); the cut rule above, now in the script, is the fix. The owner drops the staging
schema afterwards (`drop schema mizan_stage cascade;`). The script was proven end to end on the local harness (scratch database of main's
26 migrations plus one company; 199 parts staged with every returned md5 equal to the manifest, 12 of 12 per-file md5 equal, 12 blocks
applied, a second run of block 12 refused with `expected previous version … found 20261218000012`, function fingerprint equal to the
one of the files applied directly).

Repo file md5s at the commit being applied (checked equal to `md5sum supabase/migrations/202612180000*.sql` at `daffc14`; the block's md5
is of the restored text, which equals the file byte for byte; recompute if the commit differs):

| file | md5 |
|---|---|
| `20261218000001_inv_catalog.sql` | `0547a8903af3bb2b03abf52fa44f7863` |
| `20261218000002_acc_control_accounts.sql` | `e1c35223feb6a72ee60575ae42d2f84d` |
| `20261218000003_inv_scale_barcode.sql` | `70f7772db7a53c069914783f683737a3` |
| `20261218000004_inv_stock_engine.sql` | `4d214933b4f89f3abc391f310ded9646` |
| `20261218000005_acc_cost_confidentiality.sql` | `573281d8f4ca97194d71dba1a23d5f93` |
| `20261218000006_inv_opening_stock.sql` | `be916439f72936f080c5b8c29accd44e` |
| `20261218000007_inv_transfers.sql` | `e3a7f232b292012180a3a1c14b5f338f` |
| `20261218000008_platform_approval_context.sql` | `a2002bd476f03b3cd0d4f40149023e96` |
| `20261218000009_inv_counts.sql` | `2890b439917e160fc04c8b0d93c5c6b0` |
| `20261218000010_inv_adjustments.sql` | `22425f4feaa224885b76e7528d684cb1` |
| `20261218000011_inv_imports_reports.sql` | `edfa834e1b33376174d248a833d011dd` |
| `20261218000012_inv_ui_reads.sql` | `10bec966f7c21726b260930039b9649c` |

Sizes for the staged-text check of step 3 (file bytes · base64 characters · parts of at most 6000 characters):

| file | bytes | base64 characters | parts |
|---|---|---|---|
| `20261218000001_inv_catalog.sql` | 89658 | 119544 | 20 |
| `20261218000002_acc_control_accounts.sql` | 112106 | 149476 | 25 |
| `20261218000003_inv_scale_barcode.sql` | 4304 | 5740 | 1 |
| `20261218000004_inv_stock_engine.sql` | 65897 | 87864 | 15 |
| `20261218000005_acc_cost_confidentiality.sql` | 153926 | 205236 | 35 |
| `20261218000006_inv_opening_stock.sql` | 51993 | 69324 | 12 |
| `20261218000007_inv_transfers.sql` | 67915 | 90556 | 16 |
| `20261218000008_platform_approval_context.sql` | 10345 | 13796 | 3 |
| `20261218000009_inv_counts.sql` | 61629 | 82172 | 14 |
| `20261218000010_inv_adjustments.sql` | 64355 | 85808 | 15 |
| `20261218000011_inv_imports_reports.sql` | 175447 | 233932 | 39 |
| `20261218000012_inv_ui_reads.sql` | 194164 | 258888 | 44 |
| total | 1051739 | 1402336 | 239 |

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

-- the control and cost flags (activity "other"): 1131,1141,2111 and 1141,1142,5111,5113,5114
select string_agg(code, ',' order by code collate "C") filter (where is_control), string_agg(code, ',' order by code collate "C") filter (where is_cost_sensitive)
  from public.accounts group by company_id;

-- the two new reads: STABLE with a 15s timeout, not executable by anon
select p.proname, p.provolatile, p.proconfig from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('my_effective_permissions', 'stock_transfer_destinations');  -- s, s
select has_function_privilege('anon', 'public.my_effective_permissions(uuid)', 'execute'),
       has_function_privilege('anon', 'public.stock_transfer_destinations(uuid)', 'execute');      -- false, false

-- the private rule (O22 + R54) is not executable by the API roles and is not security definer
select p.prosecdef, has_function_privilege('authenticated', p.oid, 'execute')
  from pg_proc p where p.oid = 'private.qty_fraction_check(uuid,uuid,uuid,numeric,numeric)'::regprocedure;   -- false, false

-- the bulk price update has one definition, with the optional request id (DB I-5)
select pg_get_function_arguments(p.oid) from pg_proc p where p.proname = 'item_prices_bulk_update';
                                                     -- one row: p_company_id uuid, p_scope jsonb, p_percent numeric, p_request_id uuid DEFAULT NULL::uuid

-- nothing breaks the rules the guards check (all 0)
select count(*) from public.items i join public.item_units iu on iu.company_id = i.company_id and iu.item_id = i.id
  join public.units u on u.company_id = i.company_id and u.id = i.base_unit_id
 where iu.factor <> trunc(iu.factor) and not u.allows_fractions;
select count(*) from public.stock_transfer_lines l join public.items i on i.id = l.item_id join public.units u on u.id = i.base_unit_id
 where l.base_qty <> trunc(l.base_qty) and not u.allows_fractions and not (i.is_weighed and l.base_qty = round(l.base_qty, 3));
select count(*) from public.stock_balances sb where sb.qty <> 0;                                     -- 0 on production today

-- every function 01..12 defines has the body of the commit applied (80 rows; compare with the table below)
select p.oid::regprocedure::text as fn, md5(p.prosrc) as src_md5
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private') and p.proname in (
                    'account_deactivate', 'account_mapping_set', 'account_upsert', 'allocate_fefo', 'apply_stock_move',
                    'approval_request_v2', 'audit_log_list', 'audit_strip', 'barcode_generate', 'branch_price_set',
                    'company_update_settings', 'entry_cost_restricted', 'import_items_apply', 'import_items_rows', 'import_items_validate',
                    'inv_report_args', 'item_category_upsert', 'item_lookup', 'item_prices_bulk_update', 'item_upsert', 'journal_post',
                    'journal_reverse', 'journal_save_draft', 'lock_items', 'my_effective_permissions', 'onboarding_create_company',
                    'opening_balances_apply', 'opening_balances_undo', 'opening_balances_validate', 'opening_cost_restricted',
                    'opening_rows', 'opening_stock_apply', 'opening_stock_rows', 'opening_stock_undo', 'opening_stock_validate',
                    'price_list_upsert', 'qty_fraction_check', 'report_balance_sheet', 'report_cash_movement', 'report_count_differences',
                    'report_expiry', 'report_fx_differences', 'report_general_ledger', 'report_goods_in_transit',
                    'report_income_statement', 'report_interbranch', 'report_item_card', 'report_ledger', 'report_low_stock',
                    'report_negative_stock', 'report_scope_restricted', 'report_slow_moving', 'report_stock_balances',
                    'report_stock_valuation', 'report_tax', 'report_trial_balance', 'report_write_offs', 'role_override_set',
                    'scale_barcode_parse', 'stock_adjustment_cancel', 'stock_adjustment_post', 'stock_adjustment_reverse',
                    'stock_adjustment_save_draft', 'stock_count_cancel', 'stock_count_post', 'stock_count_record', 'stock_count_start',
                    'stock_count_submit', 'stock_ledger_guard', 'stock_transfer_cancel', 'stock_transfer_destinations',
                    'stock_transfer_receive', 'stock_transfer_save_draft', 'stock_transfer_send', 'tax_upsert', 'trim_ws', 'unit_upsert',
                    'verify_approval', 'voucher_post', 'voucher_save_draft')
 order by p.oid::regprocedure::text collate "C";

-- the function fingerprint: ONE value for all functions of public and private (name, identity arguments, md5 of the body). The order MUST be
-- explicit and independent of the database's collation: a plain `order by` gave a different md5 on production than on the local
-- database (different collations), and `order by 1` inside an aggregate is the constant 1, not a column. Expected: dbc4a61954e3e8049879e42feb67d143 | 134
select md5(string_agg(fp, ',' order by fp collate "C")), count(*)
  from (select n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' || md5(p.prosrc) as fp
          from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname in ('public', 'private') and p.prokind in ('f', 'p')
           and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')) s;
```

The expected fingerprint is the value of a database built by the files applied directly and, equal, of one built by the staged method of
§2 (local harness, PostgreSQL 16.15; `prosrc` and identity arguments do not depend on the server version, the explicit `collate "C"` makes the
order the same everywhere).

**Expected `src_md5` after the apply** (`prosrc` md5s are independent of the server version). How they were produced: on the scratch
database of §1 (main's 26 migrations + one company of activity `other`), the method of §2 run exactly as written — staging schema, base64
parts of at most 6000 characters, the staged-text check, one block per file with `set local lock_timeout`, the md5 and the previous-version check, each block
as its own single batch — then the query above restricted to the functions named by `create or replace function` in 01..12. The same 80 bodies
(and the same `proconfig`, `prosecdef`, `provolatile`, ACL of every function of `public` / `private` / `audit`) result from applying the
files with `psql -1 -f` on a fresh database; running every block a second time refuses each one at the version check and changes nothing,
and executing 12 again leaves the fingerprint identical.

| function | src_md5 |
|---|---|
| `account_deactivate(uuid,uuid)` | `41f224cf1e37bf6080c7377430840796` |
| `account_mapping_set(uuid,text,uuid,uuid)` | `edd56e0046b77f4642d3980c9f187060` |
| `account_upsert(uuid,jsonb)` | `455dae5de6f835beed119b44da57b323` |
| `approval_request_v2(uuid,uuid,text,text,jsonb)` | `c287c5f835adeedcc70880cf01d14b87` |
| `audit_log_list(uuid,jsonb)` | `26d354c36204185e2b516caecb544894` |
| `barcode_generate(uuid,uuid)` | `963063ab6c6f61788edd45c05e27512f` |
| `branch_price_set(uuid,uuid,uuid,uuid,numeric)` | `90541133f7508d4321e4f1630b4d3628` |
| `company_update_settings(uuid,jsonb)` | `945325dc5984c6427c166ea1b4065072` |
| `import_items_apply(uuid,jsonb)` | `0e63c83106156333fa8d58905ce6f41b` |
| `import_items_validate(uuid,jsonb)` | `e1fa90d26838576d0f01545d3d929803` |
| `item_category_upsert(uuid,jsonb)` | `b18f4836c4bba1228de876a07aa04b5e` |
| `item_lookup(uuid,text,uuid,uuid)` | `d9e7acc59ceab01047cee412edfb71bf` |
| `item_prices_bulk_update(uuid,jsonb,numeric,uuid)` | `b553a47c1659dad0978b455be757e559` |
| `item_upsert(uuid,jsonb)` | `2fd4e72933418fd74bb5c9fff1716575` |
| `journal_post(uuid,uuid)` | `868a26bde9b3735a4958ed5019d02924` |
| `journal_reverse(uuid,uuid,text)` | `b869074b43b79835875a6721051f1d7b` |
| `journal_save_draft(uuid,jsonb)` | `9f2f2cadc176984c8fe134d78edccc01` |
| `my_effective_permissions(uuid)` | `a78122ff9510d310f3a15e243a1030d7` |
| `onboarding_create_company(jsonb)` | `3314bc449c9f28314a627a1b847eb55d` |
| `opening_balances_apply(uuid,jsonb)` | `b251e0449bc13aef233a980e48a750ff` |
| `opening_balances_undo(uuid,text)` | `eec95e360b83a3b4a9b03994c8e278d8` |
| `opening_balances_validate(uuid,jsonb)` | `188cda1cebee087d4aeed3062abc93b8` |
| `opening_stock_apply(uuid,jsonb)` | `efa66ffd0d306e233a228bed28630237` |
| `opening_stock_undo(uuid,uuid,text)` | `8d6d927d3c16e939f34a869f772bcc29` |
| `opening_stock_validate(uuid,jsonb)` | `6e38b8fe4f1f3d17c08d5bcee430d665` |
| `price_list_upsert(uuid,jsonb)` | `87f47441ab8c41699f0fc70e89e1210f` |
| `private.allocate_fefo(uuid,uuid,uuid,numeric,date)` | `1d4e37e040069900c968772e771fa097` |
| `private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)` | `750abc84970bcd62201724a69ca4c68f` |
| `private.audit_strip(jsonb)` | `2506238d52c5c4dfbd08b703da94b6ff` |
| `private.entry_cost_restricted(uuid,uuid,jsonb)` | `0836db8b1c4cb53013b08b65903bfc94` |
| `private.import_items_rows(uuid,jsonb)` | `a1a5797b289bc0d1b7cf6938108862da` |
| `private.inv_report_args(uuid,uuid,jsonb,text)` | `e9ee1a06e4cbf216f884adaedb97fedc` |
| `private.lock_items(uuid[])` | `a65b823ace3a735a3983263ec5bef7c7` |
| `private.opening_cost_restricted(uuid)` | `362a566c46bb60f01c108c80de9cc969` |
| `private.opening_rows(uuid,jsonb)` | `0ef4c07c8548a85fb9c41e029724ade7` |
| `private.opening_stock_rows(uuid,jsonb)` | `e82fdc1626d6446b7982985320aae3d1` |
| `private.qty_fraction_check(uuid,uuid,uuid,numeric,numeric)` | `bbb65493934f469921ed6a4545ba5c63` |
| `private.report_ledger(uuid,uuid[],date,date,boolean,uuid[],text[],boolean,boolean)` | `8e21b459ec0eb86e4a233946ef70f44e` |
| `private.report_scope_restricted(uuid,uuid[],date,date,uuid[],text[],boolean)` | `89a1bb44c711f5457a59f5d5d05e5e43` |
| `private.stock_ledger_guard()` | `0cce4d9cf7ce9b11034081071e919591` |
| `private.trim_ws(text)` | `6ba20c93c7aa5c339c659c9500fd7d55` |
| `private.verify_approval(uuid,jsonb,text,jsonb)` | `1334c99d88dac5c55470b4078d5a75ee` |
| `report_balance_sheet(uuid,jsonb)` | `ac8917ca87e79a3e6b949be37346183b` |
| `report_cash_movement(uuid,jsonb)` | `a9ac406f8d0df9db5e59f6e303634395` |
| `report_count_differences(uuid,jsonb)` | `4ca9210fed7ac9f196bb4d4dfe98ca84` |
| `report_expiry(uuid,jsonb)` | `7ec783b9ea11ce021a1766b4a00377fa` |
| `report_fx_differences(uuid,jsonb)` | `ff0883bff32c5ac4a03c6fc1971d8d1e` |
| `report_general_ledger(uuid,jsonb)` | `2616de8e06ce0168049412d8e6e96567` |
| `report_goods_in_transit(uuid,jsonb)` | `56d5ccb99d7f754019d58596e1261fd7` |
| `report_income_statement(uuid,jsonb)` | `bea0f6e2ea0e027501c6078887063480` |
| `report_interbranch(uuid,jsonb)` | `49f44d21e55312469cae025571d4bb97` |
| `report_item_card(uuid,jsonb)` | `0e9ba916a8c97587551187d0f7fc79dc` |
| `report_low_stock(uuid,jsonb)` | `9bfacaf4187605b5838eb4e4b69da00a` |
| `report_negative_stock(uuid,jsonb)` | `45ff87d4da8baf410afdb70fe42b7537` |
| `report_slow_moving(uuid,jsonb)` | `eeaaece32ae8fbbba1c33f6f077fe971` |
| `report_stock_balances(uuid,jsonb)` | `f3248219aaa1553815c0c82f45bc8b2d` |
| `report_stock_valuation(uuid,jsonb)` | `f6aea78701e6a96f9148b6fba9596321` |
| `report_tax(uuid,jsonb)` | `49f54b771c1eb72f8e710d2c0fb1ee41` |
| `report_trial_balance(uuid,jsonb)` | `25629a5e029c575f47381ef2f622e059` |
| `report_write_offs(uuid,jsonb)` | `4e7b473a198ab303a5d91f401c19aabc` |
| `role_override_set(uuid,text,text,boolean)` | `5423336be746e98b16c6662d248b076c` |
| `scale_barcode_parse(uuid,text)` | `68d57523abdcdd21f52d28bff0783df2` |
| `stock_adjustment_cancel(uuid,uuid,text)` | `02844181ebe86335cc2c36baaf4b9d20` |
| `stock_adjustment_post(uuid,uuid,jsonb,uuid)` | `5f7a53c6e3fa6f8d14048a51281750e7` |
| `stock_adjustment_reverse(uuid,uuid,text,jsonb,uuid)` | `3a6e185041cc58ca300c067b54bcdee9` |
| `stock_adjustment_save_draft(uuid,jsonb)` | `a3f80232a553a46c1896450b68814c21` |
| `stock_count_cancel(uuid,uuid,text)` | `2274ae0c477137d1726be93893a15d9d` |
| `stock_count_post(uuid,uuid)` | `66624639d35e8f03637119c7a974314c` |
| `stock_count_record(uuid,uuid,jsonb)` | `ffb41739a9fd1747ffd790282c128b72` |
| `stock_count_start(uuid,uuid,jsonb)` | `c9235e59c6e4064f832a1f155db3cda8` |
| `stock_count_submit(uuid,uuid)` | `552f7e5fa0f9769014bbc96adc3b2f3e` |
| `stock_transfer_cancel(uuid,uuid,text)` | `7e778af716fb054495f839824520606c` |
| `stock_transfer_destinations(uuid)` | `affc0bd486a1699cf836cd597d30f4eb` |
| `stock_transfer_receive(uuid,uuid,jsonb,jsonb)` | `bf0f7f1261bcecc95595903b588d3fe6` |
| `stock_transfer_save_draft(uuid,jsonb)` | `af246d02bfd3d4cab31f24b90623d1ed` |
| `stock_transfer_send(uuid,uuid)` | `000d221730628dde13a7193303712eee` |
| `tax_upsert(uuid,jsonb)` | `639b80225ddc40e807f8e3f6d11792aa` |
| `unit_upsert(uuid,jsonb)` | `5e8e25e3b48c949d81c26f729f5e818d` |
| `voucher_post(uuid,uuid)` | `7217a6831c9257370e8f18ea1d463566` |
| `voucher_save_draft(uuid,jsonb)` | `eaea67fd082723dc6fe747ed1fc97ed9` |

Then run the signature query of §1 check 6 again (the same text, nothing else) and compare it with the rows saved before the apply. Expected:
134 rows now against 82 before. Every row that existed before is present with the same schema, name, identity arguments, result and
security mode, **except one**: `private.verify_approval(p_company uuid, p_approval jsonb, p_perm text)` is dropped by 08 and replaced by the
four-argument form `…, p_context jsonb DEFAULT NULL` (private; the old app does not call it). Of the 28 functions of §1 check 3, 27 keep
their identity and show the `src_md5` of the table above (the other pre-existing rows keep theirs); the 53 new rows are the 80 functions
that 01..12 define minus those 27. Then drop `mizan_stage` (§2.5), and only then merge and deploy the app.
