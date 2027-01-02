# Applying the T013-5b migrations to production (what a shipment cost, and the reports of imports)

Owner/controller runbook for the three migrations of branch `t013/pr5b-cost-reports`. Modelled on `docs/ops/apply-t013-5a.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | bytes | md5 of the migration | production before | production after |
|---|---|---|---|---|
| `20270207000001_import_costs.sql` | 10,066 | `140ec1951cd3f239e490b5012bad3103` | `20270206000002` | `20270207000001` |
| `20270207000002_import_expenses_report.sql` | 10,589 | `38ef59cf7869d6cd56b41b050713aef4` | `20270207000001` | `20270207000002` |
| `20270207000003_late_cost_reports.sql` | 17,485 | `0676fe5f583c3bb76aac6be41a9974be` | `20270207000002` | `20270207000003` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 180 before, 183 after the three.

What they do:

- File 1: one new function, `report_import_costs`: the cost sheet of a purchase received later.
- File 2: one new function, `report_import_expenses`: import expenses by kind, supplier, shipment or month, distributed and not.
- File 3: two bodies. Item profitability counts the cost that reached goods after they were sold, and plans each call for its own values (`plan_cache_mode`). The item card tells who sees costs of the changes of cost that no move made.
- **They only read.** No table, column, policy, permission, account or backfill; no row changed.

| function | md5(prosrc) before | after | `proconfig` before | after |
|---|---|---|---|---|
| `public.report_item_profitability(uuid,jsonb)` | `6bd8c966c5704f1109e1bc5ffd6cae64` | `fc695a4efa9c95cef088a8ef1e0b9cfa` | `search_path=""`, `statement_timeout=15s` | **the same and `plan_cache_mode=force_custom_plan`** |
| `public.report_item_card(uuid,jsonb)` | `b3378d8e8913af0a71a45f964cfb4ba9` | `8d2e72ab0050fe5a2f83f6947a13b26d` | `search_path=""`, `statement_timeout=15s` | the same |
| `public.report_import_costs(uuid,uuid)` | not there | `7f88750708357cdbcfca81ebd11a73a9` | | `search_path=""`, `statement_timeout=15s` |
| `public.report_import_expenses(uuid,jsonb)` | not there | `3762e374411ee89ac012d9bc724eb514` | | `search_path=""`, `statement_timeout=15s` |

`md5(prosrc)` does not see `proconfig`: P3 and A3 ask for it by name.
Each body is the latest one before it plus marked parts (`/*T13-5b>*/` … `/*<T13-5b*/`): `scripts/__tests__/t13-bodies.test.mjs` proves that taking them away gives back the body before, to the letter.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit, and the manual `perf` workflow run on main and on this branch: compare `report_item_profitability` (now nine calls of one session) in both, and read `report_import_costs` and `report_import_expenses` (1,000 ms each). Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1, 2, 3, in order), §3, then the Vercel deploy.
3. **Locks.** None on a table. File 3 replaces two functions: a call that runs meanwhile ends with the body it began with.

| | Result |
|---|---|
| today's app, and any tab left open, on the new database | item profitability already counts the late cost, without the line that says so; the card ignores its new key; nothing else differs |
| the new app on a database without these files | «تكلفة الشحنة», the tab «الاستيراد» and their two files fail with a message, and nothing is written: never deploy first |

**Release note.** «ربحية الأصناف تحسب الآن المصاريف التي وُزّعت بعد بيع البضاعة، فقد ترى تكلفة أعلى من قبل وربحًا أقل لأصناف كهذه. هذه التكلفة موجودة في دفاترك من يوم توزيعها، والتقرير كان لا يذكرها. أما شحن البضاعة التي أُرجعت إلى المورد فليس في ربحية الأصناف، كما كان.»
(Item profitability will show higher costs for companies that distributed expenses after selling: that cost is already in their ledger. The freight of goods sent back to the supplier is not in item profitability, as before.)

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`, but for P5.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 180, '20270206000002'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('public.report_item_profitability(uuid,jsonb)', '6bd8c966c5704f1109e1bc5ffd6cae64'),
  ('public.report_item_card(uuid,jsonb)', 'b3378d8e8913af0a71a45f964cfb4ba9')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 the settings of both, by name: {search_path="",statement_timeout=15s} on both rows, no plan_cache_mode. And neither new function is there: 0
select p.oid::regprocedure, p.proconfig from pg_proc p where p.oid in ('public.report_item_profitability(uuid,jsonb)'::regprocedure, 'public.report_item_card(uuid,jsonb)'::regprocedure);
select count(*) from pg_proc where proname in ('report_import_costs', 'report_import_expenses');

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

**P4 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different from «before»: do not apply until the difference is found. F1 holds the settings of each function, so its last value has the `plan_cache_mode` in it.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 412 `b0c1194f6a936301ab402d183f6fa679` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 1 | 413 `b3d9bc830b8cdb01e54842e3208e71f1` | the same | the same |
| after file 2 | 414 `beb53d775a713656c790ea3ed916bbd5` | the same | the same |
| after all three | 414 `9f6aff7921c908b27073ec03957387e7` | the same | the same |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270207*' --prev 20270206000002 --out /path/outside/the/repo/t013-5b-apply --label T013-5b
```

Expect exactly 3 lines with the md5 of the first table (about 11, 12 and 19 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`.

Rehearsed on the local harness (PostgreSQL 16) with these very files and this page's own SQL, on three companies with 4 claims, 5 distributions, 12 changes of value and 49 entries: files 2 and 3 first are refused, an altered text is
refused, the three are applied (38, 34 and 37 ms, the connection included), a second Run of each is refused, and no claim, answer, distribution, entry or change of value differs.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 183, '20270207000003'

-- A2 the four bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('public.report_item_profitability(uuid,jsonb)', 'fc695a4efa9c95cef088a8ef1e0b9cfa'),
  ('public.report_item_card(uuid,jsonb)', '8d2e72ab0050fe5a2f83f6947a13b26d'),
  ('public.report_import_costs(uuid,uuid)', '7f88750708357cdbcfca81ebd11a73a9'),
  ('public.report_import_expenses(uuid,jsonb)', '3762e374411ee89ac012d9bc724eb514')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 THE SETTINGS, by name, and who may execute. Four rows, each: t (definer), v (volatile), t (signed-in members), f (never anon), f (never public).
-- proconfig: {search_path="",statement_timeout=15s,plan_cache_mode=force_custom_plan} on report_item_profitability; {search_path="",statement_timeout=15s} on the other three
select p.oid::regprocedure, p.prosecdef, p.provolatile, has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth, has_function_privilege('anon', p.oid, 'EXECUTE') as anon,
       exists (select 1 from aclexplode(p.proacl) g where g.grantee = 0) as everybody, p.proconfig
  from pg_proc p where p.proname in ('report_item_profitability', 'report_item_card', 'report_import_costs', 'report_import_expenses') and p.pronamespace = 'public'::regnamespace order by 1;

-- A4 nothing that was there changed: run P6 again, the same answer. (If people worked in between, the counts may be larger by what they did.)
-- A5 = the row «after all three» of P4
```

If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. The shipment of 5a's smoke, with an open claim: «تكلفة الشحنة» on its invoice. The claim stands under «مطالبات مفتوحة، لم يرد المورد بعد».
2. Record that he refused it. The sheet: no open claim, «خسارة» with «منها ما رفضه المورد». «تكلفة الشحنة كلها» and the cost of a unit did not move.
3. Print it: «ورقة داخلية: فيها تكلفة البضاعة» at its head. Download its file: a column a kind, the same words in its last line. Print the invoice itself: nothing of the sheet is on it.
4. «تقارير المشتريات» ← «الاستيراد», by shipment: the shipment with its amount, and «لم يُوزَّع بعد» last.
5. Sell some of the goods, distribute one more expense on the shipment: «ربحية الأصناف» says «منها … سُجّلت بعد خروج البضاعة» under the item's cost; the item card has «تغيّر في التكلفة بلا حركة».
6. As a storekeeper on a phone: no button, no sheet, no tab, and no change of cost on the item card.

## 5. Known limits and rollback

- A purchase whose goods came in with it has no sheet (`not_later`): the next part of T013.
- A supplier's price credit after a sale stays out of item profitability (the accountant's answer); so does what goods sent back to the supplier cost us above his credit, which was never in it.
- **The freight of goods sent back to the supplier is not in item profitability, as before** (the accountant's answer): it stands on 5111 from the day of the return. When the distribution or the claim is cancelled, or the distribution edited, what comes back of it from 5111 is left out too. So for such an item the report and 5111 differ by that freight until the cancel.
- **«The returned units first».** The books do not store how an undo divides between goods sold and goods sent back. Of what it takes off 5111 beyond what the document itself had put there, the report leaves out the units sent back to any supplier between the two, at the document's amount a unit, and no more than there is; all of it when nothing else left. The rest is the sold goods'. This is exact when only one kind left, or when the item had no other stock and its lines carry one amount a unit. Where an item also had other stock and both sales and returns left between a distribution and its cancel, it is a stated rule and not a measurement.
- «مصاريف الاستيراد» and the sheet hold distributed amounts as they stand; the page says where the rest waits.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it does not call the two new functions, and reads the other two as the first row of §0's table says.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
