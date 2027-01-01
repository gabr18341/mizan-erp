# Applying the T013-4a migrations to production (import invoices, accounts of import expenses, expenses distributed over a shipment)

Owner/controller runbook for the six migrations of branch `t013/pr4a-distribution`. Modelled on `docs/ops/apply-t013-3.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270203000001_import_fields.sql` | `4ed0681bb3dfd58252e70af137f110f8` | `20270202000005` | `20270203000001` |
| `20270203000002_import_accounts.sql` | `e25227168bb7e0552c0402cf2e7d5655` | `20270203000001` | `20270203000002` |
| `20270203000003_distribution_tables.sql` | `b18a5c21d15c6fb5cbf8a99db5c59028` | `20270203000002` | `20270203000003` |
| `20270203000004_distribution_post.sql` | `7004ad8e48a39648b8ebcda3032cd24c` | `20270203000003` | `20270203000004` |
| `20270203000005_distribution_reads.sql` | `dba1832be2b1b8664b953f7b4cc98431` | `20270203000004` | `20270203000005` |
| `20270203000006_unspread_truck.sql` | `efd3e3f89de5e3343fa3859394d560dc` | `20270203000005` | `20270203000006` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 163 before, 169 after all six. This page supposes `20270202000005` (the tills at the turn of the year) is applied. Without it: 162 and 168,
`--prev 20270202000004`, and the «before» fingerprint of functions is «after all four» of `apply-t013-3.md`.

What they do:

- File 1: four columns on `purchase_invoices` (`is_import` false, the other three empty on every existing row), the guard that keeps an import invoice in dollars, received later, with no tax and no expense inside it, and
  `purchase_import_set`. Safe alone.
- File 2: `accounts.import_basis` (empty on every existing account), the group **«مصاريف الاستيراد»** with its ten accounts in the chart templates and in every company that has a chart, and `import_account_set`. No entry, no
  existing account changes. Safe alone.
- File 3: three tables in the schema `private` (RLS forced, no grant to anyone), and the guards: an expense, an invoice and a claim under a standing distribution. **One of the two bodies replaced**, `private.purchase_last_value_event`, learns
  that a distribution and its cancel change a cost. Safe alone: nothing writes the tables yet.
- File 4: `expense_distribution_post` and `expense_distribution_cancel`. File 5: what the pages read, and the report.
- File 6: **the other body replaced**, `private.purchase_value_unspread`, on production since T013-3. The undo of a claim (and now of a distribution) while some of the goods are in our own truck took from stock what was in hand and
  put the rest on the cost of sales with nothing sold. Now it is refused until the truck is received. It can be applied alone, and it is right for the claims of today whether or not the app is deployed.
- No existing signature, document, move or entry changes. An immediate purchase posts what it posted: `scripts/db-purchase-compare.sql`, in CI.

### The eleven accounts in existing companies

- The block `BACKFILL T13-512` gives a company the first of **512 … 519 that it does not use**, with its ten accounts under it. An account of the company's own is never touched (rehearsed: a company with its own 512 took 513).
  With none of the eight free the file stops, names the company, and nothing is applied: P4 finds it first.
- Each company's log shows eleven rows for them.

| function | md5(prosrc) before | after |
|---|---|---|
| `private.purchase_last_value_event(uuid,uuid[])` | `39fc5277535abc76cdf8d3ad100f0d6d` | `badcd4b19e36aa9892ab68f31e5edf53` |
| `private.purchase_value_unspread(uuid,text,uuid,date)` | `12f75e4f26e18a0e435f5c9931829357` | `e815335fdd0eaf8b77265007939be86a` |

What was added stands between `/*T13-4>*/` and `/*<T13-4*/`: `scripts/__tests__/t13-bodies.test.mjs` proves that taking it away gives back both bodies of `20270202000002` to the letter.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1 to 6, in order), §3, then the Vercel deploy.
3. **Lock times.** Rehearsed on three companies and a log of 1,000,000 rows (970 MB): 43, 47, 46, 41, 39 and 38 ms for the six files, the connection included. No file rewrites a table or touches `audit.log` beyond the rows of the new
   accounts; files 1 to 3 take short exclusive locks on `purchase_invoices`, `accounts`, `pay_components`, `journal_entries` and `purchase_claims`. Outside working hours all the same.
4. **The app of today on the new database goes on working.** The accounts appear in its chart and in the choice of an account of a journal or a voucher; its «دفعت مصروف» does not offer them. What it can meet only after somebody has
   distributed from the new app is refused with nothing written: cancelling the voucher or the journal of a distributed expense (its general sentence, «راجع الحقول المعلّمة», though no field is marked), and cancelling the invoice, or a
   claim made before a distribution (it asks to refresh the page). After the deploy each says what holds it. From file 6 on, cancelling a claim while some of the goods are in our truck may be refused with its old sentence, «كل ما عندنا من …
   في سيارة», though only a part is: what it asks for (receive the transfer first) is right.
5. **The new app on a database without these files:** the page of a purchase, the chart of accounts and «دفعت مصروف» cannot be read (the columns are missing). So never deploy first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 163, '20270202000005'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values ('private.purchase_last_value_event(uuid,uuid[])', '39fc5277535abc76cdf8d3ad100f0d6d'), ('private.purchase_value_unspread(uuid,text,uuid,date)', '12f75e4f26e18a0e435f5c9931829357')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 no name collision: 0 rows
select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('public', 'private') and c.relname in ('expense_distributions', 'expense_distribution_sources', 'expense_distribution_shares')
union all
select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private') and p.proname in ('purchase_import_guard', 'purchase_import_set', 'import_account_guard', 'import_account_set',
  'distribution_guard', 'expense_distribution_undo', 'purchase_goods_lock', 'expense_distribution_post', 'expense_distribution_cancel', 'expense_distributions_read', 'report_unallocated_import_expenses', 'expense_entry_tax')
union all
select table_name || '.' || column_name from information_schema.columns where table_schema in ('public', 'private')
   and ((table_name = 'purchase_invoices' and column_name in ('is_import', 'incoterm', 'bill_of_lading', 'customs_declaration_no')) or (table_name in ('accounts', 'coa_templates') and column_name = 'import_basis'));

-- P4 a company with no free code for the group: 0 rows. A row: STOP
select company_id from public.accounts where code ~ '^51[2-9]$' group by 1 having count(*) = 8;

-- P5 every company with a chart has the group 51: 0 rows
select c.id from public.companies c where exists (select 1 from public.accounts a where a.company_id = c.id) and not exists (select 1 from public.accounts a where a.company_id = c.id and a.code = '51' and a.is_group);

-- P6 the sizes, and what must be the same afterwards (A5 asks for the same md5)
select (select count(*) from public.companies c where exists (select 1 from public.accounts a where a.company_id = c.id)) as charts, (select count(*) from public.accounts) as accounts,
       (select count(*) from public.purchase_invoices) as purchases, (select count(*) from audit.log) as log_rows;
select (select md5(string_agg(to_jsonb(i)::text, '|' order by i.id)) from public.purchase_invoices i) as purchases_md5, (select md5(string_agg(to_jsonb(a)::text, '|' order by a.id)) from public.accounts a) as accounts_md5,
       (select count(*) || ' ' || coalesce(sum(debit), 0) from public.journal_lines) as entries, (select md5(string_agg(to_jsonb(k)::text, '|' order by k.company_id, k.item_id)) from public.item_costs k) as costs_md5;

-- P8 information: companies with a group 512 of their own. From now on it counts as a group of the template: account_upsert no longer recodes it and account_deactivate no longer stops it
select company_id, code, name_ar from public.accounts where code = '512';
```

**P7 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. The «before» row is that of a database at `20270202000005`. Different: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 398 `21b0b678796b5bffbfc6ffbeeb1528ce` | 2056 `36c77fe3b93a2834fc81e0b979ba3105` | 430 `4274884e22fdfd023fef31bb79ebea95` |
| after file 1 | 400 `5dd29311d30378609af48b376d5aa872` | 2060 `5ee9178aaffae02b0e3a35aa09ae94ce` | 434 `fb6189e2019f60954f427c990e6a76c0` |
| after file 2 | 402 `bba10440d8a9ccc1dac11f8d48bff60c` | 2062 `88f942e87688776bd01cafce05a1ba3b` | 438 `8b17fe4502eb75eb48e84e59d7fcc661` |
| after file 3 | 403 `ae57bdffbdbda842af976fc1f1a22fda` | 2102 `637c4e5e39fe1bbbc7e05a084bfe516c` | 444 `d5b706f7c3603fe4a48591b6ef6e0f6f` |
| after file 4 | 407 `a91135c4d3b2359bcc0a56c0624f73a9` | the same | the same |
| after file 5 | 410 `28e94bf004814c3b526a9d6476e59766` | the same | the same |
| after all six | 410 `3a4da7a8377ec5e95786e92898295be5` | the same | the same |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270203*' --prev 20270202000005 --out /path/outside/the/repo/t013-4a-apply --label T013-4a
```

Expect exactly 6 lines with the md5 of the first table (about 8, 12, 12, 37, 16 and 21 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`. They set `lock_timeout = '5s'`:
if one fails on a lock, nothing of it was applied; run it again.

Rehearsed on the local harness with these very files, on three companies with purchases received later, claims, returns and sales, one of them with a group 512 of its own: file 2 first is refused, an altered text is refused, all six are
applied, a second Run of each is refused, each company has its ten accounts, and no invoice, entry, account or cost that was there differs, but for the new empty columns.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 169, '20270203000006'

-- A2 the two bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values ('private.purchase_last_value_event(uuid,uuid[])', 'badcd4b19e36aa9892ab68f31e5edf53'), ('private.purchase_value_unspread(uuid,text,uuid,date)', 'e815335fdd0eaf8b77265007939be86a')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 every company with a chart has the ten, each a cost account, open, in one group, and nothing on them: 0 rows
select c.id from public.companies c where exists (select 1 from public.accounts a where a.company_id = c.id) and (
  (select count(*) from public.accounts a where a.company_id = c.id and a.import_basis is not null and a.is_cost_sensitive and a.is_active and a.type = 'expense') <> 10
  or (select count(distinct a.parent_id) from public.accounts a where a.company_id = c.id and a.import_basis is not null) <> 1
  or exists (select 1 from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id where l.company_id = c.id and a.import_basis is not null));

-- A4 the tables: RLS on and forced, no grant: 3 rows, t t f f; and empty: 0
select c.relname, c.relrowsecurity, c.relforcerowsecurity, has_table_privilege('authenticated', c.oid, 'SELECT') as api, has_table_privilege('anon', c.oid, 'SELECT') as anon
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'private' and c.relname like 'expense\_distribution%' and c.relkind = 'r';
select count(*) from private.expense_distributions;

-- A5 nothing that was there changed: the four values of P6
select (select md5(string_agg((to_jsonb(i) - 'is_import' - 'incoterm' - 'bill_of_lading' - 'customs_declaration_no')::text, '|' order by i.id)) from public.purchase_invoices i) as purchases_md5,
       (select md5(string_agg((to_jsonb(a) - 'import_basis')::text, '|' order by a.id)) from public.accounts a where a.import_basis is null
           and not exists (select 1 from public.accounts x where x.company_id = a.company_id and x.parent_id = a.id and x.import_basis is not null)) as accounts_md5,
       (select count(*) || ' ' || coalesce(sum(debit), 0) from public.journal_lines) as entries, (select md5(string_agg(to_jsonb(k)::text, '|' order by k.company_id, k.item_id)) from public.item_costs k) as costs_md5;

-- A6 no function of these is open to anon, and the private ones to nobody: 0 rows
select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where (n.nspname = 'public' and p.proname in ('purchase_import_set', 'import_account_set', 'expense_distribution_post', 'expense_distribution_cancel', 'expense_distributions_read', 'report_unallocated_import_expenses')
        and has_function_privilege('anon', p.oid, 'EXECUTE'))
    or (n.nspname = 'private' and p.proname in ('purchase_import_guard', 'import_account_guard', 'distribution_guard', 'expense_distribution_undo', 'purchase_goods_lock', 'expense_entry_tax', 'purchase_value_unspread') and has_function_privilege('authenticated', p.oid, 'EXECUTE'));
-- A7 = the row «after all six» of P7
```

If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. A full invoice from a dollar supplier: 100 pieces at 10 dollars, «استلام لاحق». «عدّل بيانات الاستيراد»: it is an import, FOB. Receive 60, sell 10.
2. A payment voucher of customs on «جمارك». «مصاريف استيراد غير موزعة» shows it.
3. On the invoice «وزّع مصروفًا»: choose it, by quantity. The window shows each item's cost before and after; the result says what is on the way, in stock and on the cost of sales.
4. «عدّل»: half of it. The old number is cancelled, a new one stands, and the report shows the other half.
5. Try to cancel the voucher: refused, naming the distribution.
6. «ألغِ التوزيع»: the report shows the whole amount again. The trial balance balances.
7. «السنة المالية»: nothing is closed; only look that the page opens.
8. As a storekeeper on a phone: the receipt note shows quantities alone; no expense, no distribution, no amount.

## 5. Known limits and rollback

- While some of the goods are in our own truck, a distribution or a claim may not be cancelled or edited when what is in the warehouses is worth less than what should come off it: receive the transfer first.
- A distribution dated back splits by the stock of today: the cost of what was sold since stands on the cost of sales from the distribution's day.
- A credit by hand on an import account (a refund, a transfer by journal) is not a distribution: the report shows it apart («حركات أخرى») and gives the net.
- An expense distributed after its year was closed is debit in the old year and credit in the new; the page of the financial year says so before the close.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4, and distributions already recorded stay right in the books; they can be edited or cancelled only once the new app is back.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
