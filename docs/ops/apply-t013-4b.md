# Applying the T013-4b migrations to production (an import's new expense: paid from a box, or a supplier's bill with tax)

Owner/controller runbook for the eight migrations of branch `t013/pr4b-bills`. Modelled on `docs/ops/apply-t013-4a.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270205000001_purchase_expenses.sql` | `7ff958c2a6be1efd150d5acf12f01de4` | `20270204000001` | `20270205000001` |
| `20270205000002_import_expense_post.sql` | `714c9a5c0d7fa88877b513d5a5b10fe9` | `20270205000001` | `20270205000002` |
| `20270205000003_expense_paid_from_a_box.sql` | `f30027d025149d7721873c11f8cb5656` | `20270205000002` | `20270205000003` |
| `20270205000004_distribute_a_bill.sql` | `a9d5d994a3dfa4400a7a5652a722eec4` | `20270205000003` | `20270205000004` |
| `20270205000005_bill_due_date.sql` | `706a701030e3056e59038324b06c6433` | `20270205000004` | `20270205000005` |
| `20270205000006_pay_a_bill.sql` | `d4cf42908a28132df7267089b78e3864` | `20270205000005` | `20270205000006` |
| `20270205000007_aging_of_a_bill.sql` | `af3bcbac05153fba52d685494b518044` | `20270205000006` | `20270205000007` |
| `20270205000008_tax_of_a_bill.sql` | `0d5f647160216f2d5ffbb78cce0d5f1b` | `20270205000007` | `20270205000008` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 170 before, 178 after all eight.

What they do:

- File 1: the table `purchase_expenses` (a supplier's bill for a service of an import; RLS on and forced, read by the rule of purchase invoices, written by its two functions alone), `accounts.import_customs`, and the policy of
  `payment-attachments`: who reads a bill reads its picture.
- File 2: `import_expense_post` and `import_expense_cancel`. The text of a bill's entry is its number and the supplier's own, as an invoice's: it is what the supplier's statement shows. Its dollars and its description are on the line of the expense.
  File 3: an import's expense paid from a box, through the question of a box below zero. File 4: a bill is distributed like a voucher or a journal.
- File 5: a bill stands among a supplier's debts by its due date. File 6: a payment names it, in pounds or in dollars, with the difference of rates. File 7: the age of debts and the bell. File 8: its tax in the tax report.
- No existing signature, document, move or entry changes, and with no bill recorded every report gives what it gave: `scripts/db-purchase-compare.sql`, in CI.

### The customs account in existing companies

The block `BACKFILL T13-CUSTOMS` marks one account of each company: the first under its group «مصاريف الاستيراد». No tax is set apart on it. It writes no row in the log (the trigger `audit_accounts` is off for that one statement and on
again after it). A company that renamed the group, or recoded the account, is not marked: its customs then take a tax like any service if somebody ticks it. P4 lists it, and the apply does not stop.

| function | md5(prosrc) before | after |
|---|---|---|
| `private.import_account_guard()` | `a5598118aae3a776e9fb1275e746c7f7` | `1e8ca698dc05e310addca0b6144dbc78` |
| `private.supplier_open_items(uuid,uuid,uuid[])` | `b4a1ce7ae051a29791b221608a4ab058` | `2b09fa94282ebc3480dcf065ebdad585` |
| `private.voucher_post_core(uuid,uuid,timestamp with time zone,timestamp with time zone)` | `ffbb7f88e9093b6d7f6861ef7eead44c` | `cc7b998cba94ddd9d9cf81fa7e1068b4` |
| `public.alerts_counts(uuid,jsonb)` | `9dd7376cca4862af06ed42f62abff9ab` | `46331e7a503abbe12ee9898d4de20e16` |
| `public.cash_checked_post(uuid,text,jsonb,jsonb)` | `e643129730e596222d55d7b59beaff8b` | `f4f582d1ca62fcc773bb41e3c3203bc9` |
| `public.expense_distribution_post(uuid,jsonb)` | `16c5c9230cc6344d467e56bc985bf259` | `5dc4b908aeab29157da2bb76248f16ce` |
| `public.report_ap_aging(uuid,jsonb)` | `098d730c5189d2353a13de356a67218c` | `8abedacfa24c40552bb325b63d4ab3b3` |
| `public.report_tax(uuid,jsonb)` | `8ab0abd99729576cc5b9dd4632a1495f` | `4aeb7328eeebbf09454067de5e2316e3` |
| `public.report_unallocated_import_expenses(uuid,jsonb)` | `378dc3514da73c7914e50b15aff580aa` | `35ecc63758c1ebb6d9719838e25a2e92` |
| `public.supplier_payment_post(uuid,jsonb)` | `c17e7aa6e08f90052eec56ed4d2e35d8` | `d625a5b84e3ba80a6bf380db755a5864` |

Each body is the latest one before it plus marked parts (`/*T13-4b>*/` … `/*<T13-4b*/`): `scripts/__tests__/t13-bodies.test.mjs` proves that taking them away gives back the body before, to the letter.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1 to 8, in order), §3, then the Vercel deploy.
3. **Lock times.** Rehearsed on three companies and a log of 1,000,000 rows: 53, 42, 37, 40, 33, 39, 38 and 34 ms for the eight files, the connection included. Short exclusive locks: `accounts` and `storage.objects` (file 1), `journal_entries` (file 4).
   No file rewrites a table. Outside working hours all the same.
4. **The app of today on the new database goes on working.** Nothing new is offered, no bill exists, and every screen is as before. If somebody has already recorded a bill from the new app, an old page calls it «رصيد افتتاحي» in the
   payment form, and may pay it: right figures, wrong name.
5. **The new app on a database without these files:** «سجّل مصروفًا» cannot read its lists and says so, and the page of a payment that settled an opening balance cannot be read (the table is missing). So never deploy first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 170, '20270204000001'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('private.import_account_guard()', 'a5598118aae3a776e9fb1275e746c7f7'),
  ('private.supplier_open_items(uuid,uuid,uuid[])', 'b4a1ce7ae051a29791b221608a4ab058'),
  ('private.voucher_post_core(uuid,uuid,timestamp with time zone,timestamp with time zone)', 'ffbb7f88e9093b6d7f6861ef7eead44c'),
  ('public.alerts_counts(uuid,jsonb)', '9dd7376cca4862af06ed42f62abff9ab'),
  ('public.cash_checked_post(uuid,text,jsonb,jsonb)', 'e643129730e596222d55d7b59beaff8b'),
  ('public.expense_distribution_post(uuid,jsonb)', '16c5c9230cc6344d467e56bc985bf259'),
  ('public.report_ap_aging(uuid,jsonb)', '098d730c5189d2353a13de356a67218c'),
  ('public.report_tax(uuid,jsonb)', '8ab0abd99729576cc5b9dd4632a1495f'),
  ('public.report_unallocated_import_expenses(uuid,jsonb)', '378dc3514da73c7914e50b15aff580aa'),
  ('public.supplier_payment_post(uuid,jsonb)', 'c17e7aa6e08f90052eec56ed4d2e35d8')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 no name collision: 0 rows
select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('public', 'private') and c.relname = 'purchase_expenses'
union all
select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private') and p.proname in ('import_expense_post', 'import_expense_cancel')
union all
select table_name || '.' || column_name from information_schema.columns where table_schema in ('public', 'private') and column_name = 'import_customs';

-- P4 the customs account of each company. A row with 0: information (see above), go on. A row with 2 or more: STOP
select c.id, count(a.id) from public.companies c
  left join (public.accounts a join public.accounts g on g.company_id = a.company_id and g.id = a.parent_id and g.code ~ '^51[2-9]$' and g.name_ar = 'مصاريف الاستيراد'
             and a.code = g.code || '1' and a.import_basis is not null) on a.company_id = c.id
 where exists (select 1 from public.accounts x where x.company_id = c.id) group by 1 having count(a.id) <> 1;

-- P5 no entry carries the new kind: 0
select count(*) from public.journal_entries where source_type = 'purchase_expense';

-- P6 what must be the same afterwards (keep the answer for A5)
select (select count(*) || ' ' || md5(string_agg(md5(e::text), '' order by e.id)) from public.journal_entries e) as entries, (select count(*) || ' ' || md5(string_agg(md5(e::text), '' order by e.id)) from public.voucher_allocations e) as allocations,
       (select count(*) || ' ' || md5(string_agg(md5(e::text), '' order by e.id)) from public.vouchers e) as vouchers, (select count(*) || ' ' || md5(string_agg(md5(to_jsonb(a)::text), '' order by a.id)) from public.accounts a) as accounts,
       (select count(*) from audit.log) as log_rows;

-- P8 every supplier's open debts, in their order (keep the answer for A6)
select md5(string_agg(md5(row(c.id, o.*)::text), '' order by c.id, o.ordinality)) as debts from public.companies c cross join lateral private.supplier_open_items(c.id) with ordinality o;
```

**P7 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different from «before»: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 410 `c78fd8fb7eb5f76eb256fe9f34845be1` | 2102 `637c4e5e39fe1bbbc7e05a084bfe516c` | 444 `d5b706f7c3603fe4a48591b6ef6e0f6f` |
| after file 1 | 410 `fdecc364adf59e93f92bbd0dedebe800` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 2 | 412 `7f11870dab0887ed5f8bd3b6dd5025de` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 3 | 412 `8d7ac9baaff41ba223d916981650414f` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 4 | 412 `d5fd7af31a2c3bee786877e2f407ae6f` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 5 | 412 `e95ec48590c05c044a7d4732707164ca` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 6 | 412 `a3925ab2ea6f90683334a5c7b5861271` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after file 7 | 412 `6d80cfaeca57a11ecf733469bc7b7720` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |
| after all eight | 412 `2e18d4b5a465178f01616cd22f72790d` | 2136 `11b085067fb9caf353f895a8c2335267` | 448 `7d8379417cf6c63325539bf7db270a4f` |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270205*' --prev 20270204000001 --out /path/outside/the/repo/t013-4b-apply --label T013-4b
```

Expect exactly 8 lines with the md5 of the first table (about 11, 23, 30, 35, 10, 30, 26 and 12 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`. They set `lock_timeout = '5s'`: if one fails on a lock,
nothing of it was applied; run it again.

Rehearsed on the local harness with these very files, on three companies, one of which had renamed its group: file 2 first is refused, an altered text is refused, all eight are applied, a second Run of each is refused, and no entry,
allocation, voucher, account or count of the log's rows that was there differs, nor any supplier's open debts.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 178, '20270205000008'

-- A2 the ten bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('private.import_account_guard()', '1e8ca698dc05e310addca0b6144dbc78'),
  ('private.supplier_open_items(uuid,uuid,uuid[])', '2b09fa94282ebc3480dcf065ebdad585'),
  ('private.voucher_post_core(uuid,uuid,timestamp with time zone,timestamp with time zone)', 'cc7b998cba94ddd9d9cf81fa7e1068b4'),
  ('public.alerts_counts(uuid,jsonb)', '46331e7a503abbe12ee9898d4de20e16'),
  ('public.cash_checked_post(uuid,text,jsonb,jsonb)', 'f4f582d1ca62fcc773bb41e3c3203bc9'),
  ('public.expense_distribution_post(uuid,jsonb)', '5dc4b908aeab29157da2bb76248f16ce'),
  ('public.report_ap_aging(uuid,jsonb)', '8abedacfa24c40552bb325b63d4ab3b3'),
  ('public.report_tax(uuid,jsonb)', '4aeb7328eeebbf09454067de5e2316e3'),
  ('public.report_unallocated_import_expenses(uuid,jsonb)', '35ecc63758c1ebb6d9719838e25a2e92'),
  ('public.supplier_payment_post(uuid,jsonb)', 'd625a5b84e3ba80a6bf380db755a5864')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 the table: t t t f f, and empty: 0
select relrowsecurity, relforcerowsecurity, has_table_privilege('authenticated', oid, 'SELECT') as api_reads, has_table_privilege('authenticated', oid, 'INSERT, UPDATE, DELETE') as api_writes, has_table_privilege('anon', oid, 'SELECT') as anon
  from pg_class where oid = 'public.purchase_expenses'::regclass;
select count(*) from public.purchase_expenses;

-- A4 one customs account for each company, but those P4 listed: the same rows as P4. And the trigger of the log is on again: O
select c.id, count(a.id) filter (where a.import_customs) from public.companies c join public.accounts a on a.company_id = c.id group by 1 having count(a.id) filter (where a.import_customs) <> 1;
select tgenabled from pg_trigger where tgrelid = 'public.accounts'::regclass and tgname = 'audit_accounts';

-- A5 nothing that was there changed: the answer of P6 (log_rows may be larger only by what people did meanwhile)
select (select count(*) || ' ' || md5(string_agg(md5(e::text), '' order by e.id)) from public.journal_entries e) as entries, (select count(*) || ' ' || md5(string_agg(md5(e::text), '' order by e.id)) from public.voucher_allocations e) as allocations,
       (select count(*) || ' ' || md5(string_agg(md5(e::text), '' order by e.id)) from public.vouchers e) as vouchers, (select count(*) || ' ' || md5(string_agg(md5((to_jsonb(a) - 'import_customs')::text), '' order by a.id)) from public.accounts a) as accounts,
       (select count(*) from audit.log) as log_rows;

-- A6 the answer of P8: no bill exists, so no debt moved
select md5(string_agg(md5(row(c.id, o.*)::text), '' order by c.id, o.ordinality)) as debts from public.companies c cross join lateral private.supplier_open_items(c.id) with ordinality o;

-- A7 who may execute: 0 rows. The two new functions: signed-in members, never anon; the three private ones replaced here: neither
select p.oid::regprocedure as fn, x.who, has_function_privilege(x.who, p.oid, 'EXECUTE') as may
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace cross join (values ('anon'), ('authenticated')) as x(who)
 where ((n.nspname = 'public' and p.proname in ('import_expense_post', 'import_expense_cancel')) or (n.nspname = 'private' and p.proname in ('import_account_guard', 'supplier_open_items', 'voucher_post_core')))
   and has_function_privilege(x.who, p.oid, 'EXECUTE') is distinct from (n.nspname = 'public' and x.who = 'authenticated');

-- A8 the guard of a distributed entry knows the three kinds: one row, naming manual, voucher and purchase_expense
select pg_get_triggerdef(oid) from pg_trigger where tgrelid = 'public.journal_entries'::regclass and tgname = 'distribution_guard';
-- A9 = the row «after all eight» of P7
```

If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. On an import invoice, «وزّع مصروفًا», then «سجّل مصروفًا جديدًا»: clearance, on a supplier's account, 300 and a tax of 51. It joins the distribution with 300. Distribute it.
2. Open the bill from the distribution: 351 owed, 300 distributed. «ألغِ الفاتورة» is not there: the page says that the distribution holds it.
3. «سدّد المورد»: the form calls it «فاتورة مصروف» with its number. Pay it. The bill says it was paid.
4. «تقرير الضريبة»: the input tax holds its 51.
5. Cancel the payment, then «ألغِ التوزيع» and choose «ألغِه أيضًا»: the bill is cancelled, and the report of expenses not distributed does not show it.
6. «مصاريف استيراد غير موزعة», «سجّل مصروفًا»: freight, 10 from a cash box. It is an ordinary expense voucher. Cancel it.
7. The trial balance balances.
8. As a storekeeper on a phone: no button, no page, no amount of any of it.

## 5. Known limits and rollback

- A bill is never edited: cancel it and record it again. One that is distributed or paid is not cancelled before the distribution and the payment are.
- A supplier's terms changed later do not move the due date of a bill that is recorded.
- Money paid to a supplier while an earlier payment of theirs was being cancelled may stay on their account unassigned, as with invoices today; the supplier's balance is right.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4, and the bills already recorded stay right in the books; they can be cancelled only once the new app is back.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
