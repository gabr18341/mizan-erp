# Applying the T013-5b migrations to production (what a shipment cost, and the reports of imports)

Owner/controller runbook for the three migrations of branch `t013/pr5b-cost-reports`. Modelled on `docs/ops/apply-t013-5a.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | bytes | md5 of the migration | production before | production after |
|---|---|---|---|---|
| `20270207000001_import_costs.sql` | 10,066 | `140ec1951cd3f239e490b5012bad3103` | `20270206000002` | `20270207000001` |
| `20270207000002_import_expenses_report.sql` | 10,589 | `38ef59cf7869d6cd56b41b050713aef4` | `20270207000001` | `20270207000002` |
| `20270207000003_late_cost_reports.sql` | 7,701 | `7c9033d9309f7d7c4ec094206d7bb782` | `20270207000002` | `20270207000003` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 180 before, 183 after the three.

What they do:

- File 1: one new function, `report_import_costs`: the cost sheet of a purchase received later.
- File 2: one new function, `report_import_expenses`: import expenses by kind, supplier, shipment or month, distributed and not.
- File 3: one body. The item card tells who sees costs of the changes of cost that no move made.
- **They only read.** No table, column, policy, permission, account or backfill; no row changed.

| function | md5(prosrc) before | after | `proconfig` before | after |
|---|---|---|---|---|
| `public.report_item_card(uuid,jsonb)` | `b3378d8e8913af0a71a45f964cfb4ba9` | `8d2e72ab0050fe5a2f83f6947a13b26d` | `search_path=""`, `statement_timeout=15s` | the same |
| `public.report_import_costs(uuid,uuid)` | not there | `7f88750708357cdbcfca81ebd11a73a9` | | `search_path=""`, `statement_timeout=15s` |
| `public.report_import_expenses(uuid,jsonb)` | not there | `3762e374411ee89ac012d9bc724eb514` | | `search_path=""`, `statement_timeout=15s` |

**Item profitability is not touched**: P2 and A2 both ask for the body of today, `6bd8c966c5704f1109e1bc5ffd6cae64`.
The card's body is the latest one before it plus marked parts (`/*T13-5b>*/` … `/*<T13-5b*/`): `scripts/__tests__/t13-bodies.test.mjs` proves that taking them away gives back the body before, to the letter.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit, and the manual `perf` workflow run on main and on this branch: read `report_import_costs` and `report_import_expenses` (1,000 ms each). Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1, 2, 3, in order), §3, then the Vercel deploy.
3. **Locks.** None on a table. File 3 replaces one function: a call that runs meanwhile ends with the body it began with.

| | Result |
|---|---|
| today's app, and any tab left open, on the new database | the card ignores its new key; nothing else differs |
| the new app on a database without these files | «تكلفة الشحنة», the tab «الاستيراد» and their two files fail with a message, and nothing is written: never deploy first |

**Release note.** «لكل شحنة تُستلم لاحقًا ورقة «تكلفة الشحنة»: من أين جاءت تكلفتها وأين ذهبت. وفي تقارير المشتريات تبويب «الاستيراد» لمصاريف الاستيراد. وبطاقة الصنف تقول لمن يرى التكلفة متى تغيّرت تكلفته بلا حركة، وبأي مستند. ربحية الأصناف كما هي في هذا الإصدار، والمصاريف التي توزَّع بعد البيع تدخلها في الإصدار التالي.»
(A cost sheet for each shipment, the tab of import expenses, the changes of cost on the item card. Item profitability is unchanged in this release; expenses distributed after the sale reach it in the next.)

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`. (There is no P5.)

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 180, '20270206000002'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('public.report_item_profitability(uuid,jsonb)', '6bd8c966c5704f1109e1bc5ffd6cae64'),
  ('public.report_item_card(uuid,jsonb)', 'b3378d8e8913af0a71a45f964cfb4ba9')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 the settings of both, by name: {search_path="",statement_timeout=15s} on both rows. And neither new function is there: 0
select p.oid::regprocedure, p.proconfig from pg_proc p where p.oid in ('public.report_item_profitability(uuid,jsonb)'::regprocedure, 'public.report_item_card(uuid,jsonb)'::regprocedure);
select count(*) from pg_proc where proname in ('report_import_costs', 'report_import_expenses');

-- P6 what must be the same afterwards (keep the answer for A4)
select (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claims e) as claims, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.purchase_claim_settlements e) as answers,
       (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from private.expense_distributions e) as distributions,
       (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.journal_entries e) as entries, (select count(*) || ' ' || md5(coalesce(string_agg(md5(e::text), '' order by e.id), '')) from public.item_value_shifts e) as shifts;
```

**P4 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different from «before»: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 412 `b0c1194f6a936301ab402d183f6fa679` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 1 | 413 `b3d9bc830b8cdb01e54842e3208e71f1` | the same | the same |
| after file 2 | 414 `beb53d775a713656c790ea3ed916bbd5` | the same | the same |
| after all three | 414 `b983ee1de337f0e06401561e979720ea` | the same | the same |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270207*' --prev 20270206000002 --out /path/outside/the/repo/t013-5b-apply --label T013-5b
```

Expect exactly 3 lines with the md5 of the first table (about 11, 12 and 9 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`.

Rehearsed on the local harness (PostgreSQL 16) with these very files and this page's own SQL, on three companies with 4 claims, 5 distributions, 12 changes of value and 49 entries: files 2 and 3 first are refused, an altered text is
refused, the three are applied (34, 33 and 34 ms, the connection included), a second Run of each is refused, and no claim, answer, distribution, entry or change of value differs.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 183, '20270207000003'

-- A2 the three bodies, and item profitability as it was: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('public.report_item_profitability(uuid,jsonb)', '6bd8c966c5704f1109e1bc5ffd6cae64'),
  ('public.report_item_card(uuid,jsonb)', '8d2e72ab0050fe5a2f83f6947a13b26d'),
  ('public.report_import_costs(uuid,uuid)', '7f88750708357cdbcfca81ebd11a73a9'),
  ('public.report_import_expenses(uuid,jsonb)', '3762e374411ee89ac012d9bc724eb514')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 THE SETTINGS, by name, and who may execute. Four rows, each: t (definer), v (volatile), t (signed-in members), f (never anon), f (never public).
-- proconfig: {search_path="",statement_timeout=15s} on all four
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
5. Keep some of the goods, distribute one more expense on the shipment: the item card has «تغيّر في التكلفة بلا حركة».
6. As a storekeeper on a phone: no button, no sheet, no tab, and no change of cost on the item card.

## 5. Known limits and rollback

- A purchase whose goods came in with it has no sheet (`not_later`): the next part of T013.
- **Item profitability is unchanged in this release**: an expense distributed after the sale stands on 5111 and not in that report, as today. It comes with `docs/ops/apply-t013-5c.md`.
- «مصاريف الاستيراد» and the sheet hold distributed amounts as they stand; the page says where the rest waits.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it does not call the two new functions, and reads the other two as the first row of §0's table says.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
