# Applying the T013-5c migration to production (the late cost in item profitability)

Owner/controller runbook for the one migration of branch `t013/pr5c-profitability-late-cost`, after the three of `docs/ops/apply-t013-5b.md`. Nothing here is run by CI and every check is read-only. The release order is
`docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | bytes | md5 of the migration | production before | production after |
|---|---|---|---|---|
| `20270208000001_item_profitability_late_cost.sql` | 10,428 | `a2a841bf4547438cd20f13cc1d93c783` | `20270207000003` | `20270208000001` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 183 before, 184 after.

One body: item profitability counts the cost that reached goods after they were sold, and plans each call for its own values (`plan_cache_mode`). **It only reads**: no table, column, policy, permission or backfill; no row changed.

| function | md5(prosrc) before | after | `proconfig` before | after |
|---|---|---|---|---|
| `public.report_item_profitability(uuid,jsonb)` | `6bd8c966c5704f1109e1bc5ffd6cae64` | `66f8068700ba8a067fc3e8962ef0adaf` | `search_path=""`, `statement_timeout=15s` | **the same and `plan_cache_mode=force_custom_plan`** |

`md5(prosrc)` does not see `proconfig`: P3 and A3 ask for it by name. The body is the one before plus marked parts (`/*T13-5c>*/` … `/*<T13-5c*/`): `scripts/__tests__/t13-bodies.test.mjs`.

## 0. Order: THE DATABASE FIRST

CI green on the final commit, the manual `perf` workflow on main and on this branch (`report_item_profitability`, nine calls of one session, 3,000 ms), a dump (`docs/ops/backup-restore.md` §1), then §1, §2, §3 and the Vercel deploy. No lock on a table.
Today's app on the new database counts the late cost without the line that says so; the new app on the old database shows the report as today. Neither fails.

**Release note.** «ربحية الأصناف تحسب الآن المصاريف التي وُزّعت بعد بيع البضاعة، فقد ترى تكلفة أعلى من قبل وربحًا أقل لأصناف كهذه. هذه التكلفة موجودة في دفاترك من يوم توزيعها، والتقرير كان لا يذكرها. أما شحن البضاعة التي أُرجعت إلى المورد فليس في ربحية الأصناف، كما كان.»
(Item profitability will show higher costs for companies that distributed expenses after selling: that cost is already in their ledger. The freight of goods sent back to the supplier is not in item profitability, as before.)

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`, but for P5.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 183, '20270207000003'

-- P2, P3 one row: 6bd8c966c5704f1109e1bc5ffd6cae64  {search_path="",statement_timeout=15s}. Another md5: the function is not the one this file was copied from. STOP.
select md5(prosrc), proconfig from pg_proc where oid = 'public.report_item_profitability(uuid,jsonb)'::regprocedure;

-- P5 receipts undone before 5a that gave a late cost back and left no trace: expected 0 rows. From now on item profitability reads the trace: for each row here it keeps that amount too much, and the books are right.
-- Keep the list and GO ON: one insert by hand for each, decided by the controller (the part of a price credit is in `back` too and must be taken out first).
select e.company_id, n.number, e.entry_date, sum(l.credit - l.debit) as back
  from public.journal_entries e join public.receipt_notes n on n.company_id = e.company_id and n.id = e.source_id join public.journal_lines l on l.company_id = e.company_id and l.entry_id = e.id
  join public.accounts a on a.company_id = l.company_id and a.id = l.account_id and a.system_key = 'cogs'
 where e.source_type = 'receipt_note_adjust' and not exists (select 1 from public.item_value_shifts h where h.company_id = e.company_id and h.source_type = 'receipt_note' and h.source_id = n.id) group by 1, 2, 3;

-- P6 what must be the same afterwards (keep the answer for A4)
select (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claims e) as claims, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claim_settlements e) as answers,
       (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from private.expense_distributions e) as distributions,
       (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.journal_entries e) as entries, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.item_value_shifts e) as shifts;
```

**P4 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. F1 holds the settings of each function.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 414 `b983ee1de337f0e06401561e979720ea` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after | 414 `1cd62aa19152f8919bb5bc1e943ec0c1` | the same | the same |

## 2. The apply

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270208*' --prev 20270207000003 --out /path/outside/the/repo/t013-5c-apply --label T013-5c
```

Expect one line with the md5 of the first table. Run it WHOLE: `Success. No rows returned`.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 184, '20270208000001'

-- A2, A3 one row: 66f8068700ba8a067fc3e8962ef0adaf  {search_path="",statement_timeout=15s,plan_cache_mode=force_custom_plan}  t  v  t  f
select md5(prosrc), proconfig, prosecdef, provolatile, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where oid = 'public.report_item_profitability(uuid,jsonb)'::regprocedure;

-- A4 nothing that was there changed: run P6 again, the same answer. A5 = the row «after» of P4
```

## 4. Smoke test (owner, the test merchant account)

Sell some of a shipment's goods, distribute one more expense on it: «ربحية الأصناف» says «منها … سُجّلت بعد خروج البضاعة» under the item's cost. Cancel the distribution: the line is gone. Its file has a column «منها تكلفة متأخرة» only while some item has one.

## 5. Known limits and rollback

- A supplier's price credit after a sale stays out of item profitability (the accountant's answer); so does what goods sent back to the supplier cost us above his credit, which was never in it.
- **The freight of goods sent back to the supplier is not in item profitability, as before** (the accountant's answer): it stands on 5111 from the day of the return. What a cancel or an edit brings back of it from 5111 is left out too.
- **«The returned units first».** The books do not store how an undo divides between goods sold and goods sent back. Of what it takes off 5111 beyond what the document itself had put there, the report leaves out the units sent back to any supplier
  between the two at the document's amount a unit, never less than their share of the units that left and never more than there is; all of it when nothing else left. The rest is the sold goods'.
- **Where it is not exact:**
  1. *Other stock.* The item also had other stock, and both sales and returns left between the document and its cancel: a stated rule, not a measurement.
  2. *One item on two lines of one invoice that carry different freight a unit, received on two sides of the distribution*, with a sale, a return and the cancel. The report can then stand on either side of the true cost (1,000 and 10 a unit,
     5,000 distributed, one sold: 259.95 where 505 is true). It can even be below zero (80 and 10 a unit, 5,000, one sold: -149.44 where 45 is true). That is the books' own figure: the cancel takes the units in the order they came, and 5111 says
     the same -149.44 when nothing is sent back.
  3. *Cancelled, then a customer brings the goods back, then they go to the supplier.* The customer's goods come back at the cost of their sale, freight in it; the return to the supplier puts that freight on 5111, and its entry is not read. The
     report keeps what the cancel took off: 10 at 100, 100 distributed, five sold, cancelled, the five back, all ten returned: -50 on an item of quantity 0, a profit of 50 that is not there; 5111 says 0. Entering the same expense again gives 0.
     The same through a sale that was not delivered.
- **Goods written off.** When a distribution is cancelled after some of its goods were written off, their part comes back on 5111 and the report follows it: an item never sold can show a cost below zero (10 received, 100 distributed, 2 written off,
  cancelled: -20).
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5.
