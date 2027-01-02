# Applying the T013-5a migrations to production (a claim that asks for the freight too; the trace of an undone receipt)

Owner/controller runbook for the two migrations of branch `t013/pr5a-claim-freight`. Modelled on `docs/ops/apply-t013-4b.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | bytes | md5 of the migration | production before | production after |
|---|---|---|---|---|
| `20270206000001_claim_with_expenses.sql` | 33,747 | `775b5b4fac670cb146ef706bbcf1abc4` | `20270205000008` | `20270206000001` |
| `20270206000002_receipt_undo_trace.sql` | 14,910 | `9d83c540af9365d54aaf1161cb0dc787` | `20270206000001` | `20270206000002` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 178 before, 180 after both.

What they do:

- File 1: on an import, a claim may also ask the supplier for the freight and expenses distributed on the lost goods (`includes_expenses`), at the invoice's rate. Without the key a claim is what it was, to the letter.
- File 2: when a receipt is undone after a late cost had gone onto the cost of sales, the part that comes back off 5111 leaves one row an item in `item_value_shifts` (source `receipt_note`). No figure, entry or move of the
  reversal changes, and nothing reads the row yet.
- No new table, column, policy, permission, account or function, no backfill, no row changed. One check is widened: the sources of `item_value_shifts`.

| function | md5(prosrc) before | after |
|---|---|---|
| `public.purchase_claim_post(uuid,jsonb)` | `e906a87244e3c96bd6c633e8bcd7a6ec` | `1a42b30985fcae7b0f7e6eea4c8cf55b` |
| `public.receipt_note_reverse(uuid,uuid,text,uuid)` | `32ce671cc1a11e982bfe917605002d75` | `eb5c2c51d3e768e8a6d33fa8dac47ad1` |

Each body is the latest one before it plus marked parts (`/*T13-5a>*/` … `/*<T13-5a*/`): `scripts/__tests__/t13-bodies.test.mjs` proves that taking them away gives back the body before, to the letter.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit, and the manual `perf` workflow run on it (it holds a new check, `purchase_claim_post_200_lines_expenses`). Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1 and 2, in order), §3, then the Vercel deploy.
3. **Locks.** File 1 takes none on a table. File 2 takes a short exclusive lock on `item_value_shifts` and reads its few rows once for the check.

| | Result |
|---|---|
| today's app, and any tab left open, on the new database | never sends the key: every claim is posted as before |
| the new app on a database without these files | the ticked box is refused («هذه الميزة لم تكتمل بعد على الخادم»), nothing is written, and **on a CIF import the box is ticked by itself**: never deploy first |

The box is always sent as it is shown, so «database first» is the whole remedy.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`, but for P5.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 178, '20270205000008'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('public.purchase_claim_post(uuid,jsonb)', 'e906a87244e3c96bd6c633e8bcd7a6ec'),
  ('public.receipt_note_reverse(uuid,uuid,text,uuid)', '32ce671cc1a11e982bfe917605002d75')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P4 no claim has a freight yet: 0
select count(*) from public.purchase_claims where includes_expenses or freight_amount <> 0;

-- P5 receipts undone before today that gave a late cost back: expected 0 rows. If there are any, keep the list and GO ON: the books are right; once item profitability reads the trace (the part after 5b), it keeps that amount too much.
-- One insert by hand for each, decided by the controller (the part of a price credit is in `back` too and must be taken out first).
select e.company_id, n.number, e.entry_date, sum(l.credit - l.debit) as back
  from public.journal_entries e join public.receipt_notes n on n.company_id = e.company_id and n.id = e.source_id join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
  join public.accounts a on a.company_id = l.company_id and a.id = l.account_id and a.system_key = 'cogs' where e.source_type = 'receipt_note_adjust' group by 1, 2, 3;

-- P6 what must be the same afterwards (keep the answer for A4)
select (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claims e) as claims, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claim_settlements e) as answers,
       (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.journal_entries e) as entries, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.item_value_shifts e) as shifts;

-- P7 the name of the check that file 2 widens: one row, item_value_shifts_source_type_check, with three sources
select conname, pg_get_constraintdef(oid) from pg_constraint where conrelid = 'public.item_value_shifts'::regclass and conname like '%source_type%';
```

**P3 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different from «before»: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 412 `2e18d4b5a465178f01616cd22f72790d` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 1 | 412 `ca62dea6c3868ffdf7cd2b295888bf00` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after both | 412 `b0c1194f6a936301ab402d183f6fa679` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |

The fingerprint does not see a check: A3 asks for it by name.

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270206*' --prev 20270205000008 --out /path/outside/the/repo/t013-5a-apply --label T013-5a
```

Expect exactly 2 lines with the md5 of the first table (about 35 and 16 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`. They set `lock_timeout = '5s'`: if one fails on a lock,
nothing of it was applied; run it again.

Rehearsed on the local harness (PostgreSQL 16) with these very files and this page's own SQL, on four companies with 24 claims, 80 changes of value and 448 entries: file 2 first is refused, an altered text is refused,
both are applied (101 and 111 ms, the connection included), a second Run of each is refused, and no claim, answer, entry or change of value differs.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 180, '20270206000002'

-- A2 the two bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('public.purchase_claim_post(uuid,jsonb)', '1a42b30985fcae7b0f7e6eea4c8cf55b'),
  ('public.receipt_note_reverse(uuid,uuid,text,uuid)', 'eb5c2c51d3e768e8a6d33fa8dac47ad1')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 the check names four sources, receipt_note among them: one row
select conname, pg_get_constraintdef(oid) from pg_constraint where conrelid = 'public.item_value_shifts'::regclass and conname like '%source_type%';

-- A4 nothing that was there changed: the answer of P6
select (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claims e) as claims, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claim_settlements e) as answers,
       (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.journal_entries e) as entries, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.item_value_shifts e) as shifts;

-- A5 who may execute, as before: both security definer, search_path empty, signed-in members and never anon: t, {search_path=""}, t, f on both rows
select p.oid::regprocedure, p.prosecdef, p.proconfig, has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth, has_function_privilege('anon', p.oid, 'EXECUTE') as anon
  from pg_proc p where p.oid in ('public.purchase_claim_post(uuid,jsonb)'::regprocedure, 'public.receipt_note_reverse(uuid,uuid,text,uuid)'::regprocedure);
-- A6 = the row «after both» of P3
```

If people worked between P6 and A4, the counts may be larger by what they did; compare again on the rows that were there.
If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. A small import in dollars, terms CIF, received later: 50 at 40 USD at 2,500. Distribute an expense of 1,868,000 by quantity. Receive 48.
2. «أغلق الباقي»: the box «المطالبة تشمل الشحن والمصاريف» is ticked. It says 29.89 on top of the goods, 109.89 in all. Record it. The note and the claim's page say both figures.
3. «سجّل رد المورد»: under the amount, 29.89 of freight. He accepts 109.30: open 0.59.
4. Open the credit note and print it: «قيمة البضاعة» 79.57, «الشحن والمصاريف» 29.73, total 109.30, dollars alone. His statement shows 109.30 and no freight.
5. Cancel the answer, then the claim: two units are awaited again with 74,720 of expenses. The trial balance balances.
6. As a storekeeper on a phone: no button, no claim, no amount of any of it.

## 5. Known limits and rollback

- The freight is all the expenses distributed on the lost goods when the claim is posted, and nobody types or lowers it. An expense distributed after the claim does not enter it, and holds the claim's cancel until it is itself cancelled.
- «مشتريات» in the purchases summary counts the goods' part of an accepted claim as a return (80.00), while the credit note and his statement say goods and freight (109.89): by design.
- A claim with its freight that he refuses is a loss whole. To spread the freight over what arrived: cancel the claim, record it without the freight. Both dialogs say so.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: claims recorded with their freight stay right in the books, and today's app settles and cancels them with their whole amount; it only does not name the freight.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
