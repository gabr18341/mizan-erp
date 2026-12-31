# Applying the T013-3 migrations to production (returns, credit notes and claims on a purchase received later, account 1156)

Owner/controller runbook for the four migrations of branch `t013/pr3-claims-returns`. Modelled on `docs/ops/apply-t013-2.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270202000001_claims_tables.sql` | `33711b58258a6be87f7cac0dbbc3e309` | `20270201000001` | `20270202000001` |
| `20270202000002_value_spread.sql` | `2c022f9a10defab412513d7651940385` | `20270202000001` | `20270202000002` |
| `20270202000003_claims.sql` | `7dd985ae9bf54ad294aa82f7ca66321f` | `20270202000002` | `20270202000003` |
| `20270202000004_later_returns.sql` | `7b71208da3a2568df474efdf1655124e` | `20270202000003` | `20270202000004` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: 158 before, 162 after all four (157 and 161 on a harness). If another change was applied since, P1 says so: find it before going on.

What they do:

- File 1: the system account **1156 «مطالبات على الموردين»** (key `supplier_claims`) in the chart templates and in every existing company; five tables (RLS forced, read-only for the API); the columns of a claim's credit
  note on `purchase_returns` (`claim_settlement_id`, `freight_amount`, and those of its cancel), empty on every existing row. Safe alone.
- File 2: the functions that put a cost on what arrived and take it back, and three bodies that know them (the cancel of a receipt note, the undo of an opening stock, the last day a cost changed).
- File 3: the RPCs `purchase_claim_post`, `purchase_claim_settle`, `purchase_claim_cancel`, `purchase_claim_settlement_cancel`; the cancel of an invoice and the stop of a branch know a claim.
- File 4: returns and credit notes of a purchase received later (`purchase_return_post`), and the two reports that read a claim's credit note.
- **Two date floors, each one marked block** (`/*DATE FLOOR>*/ … /*<DATE FLOOR*/`), so that either can be taken out or changed alone: an answer of the supplier is not dated before the last cancelled answer of the same claim
  (file 3, `purchase_claim_settle`); a return or a price credit on a purchase received later is not dated before the last day a receipt note or a claim of that invoice was cancelled (file 4, `purchase_return_post`).
- **Until file 3 nothing can write a claim**, so a stop between two files leaves a working system.
- **Same signatures, owner, security, settings and grants** for the nine functions replaced. No existing document, move or entry is changed. An immediate purchase posts what it posted:
  `scripts/db-purchase-compare.sql` (300 generated purchases, 180 chains of returns and price credits, and eight cases of the edges in each company, in CI).

### The account 1156 in existing companies

- The block `BACKFILL T13-1156` finds the account by its **key**, never by its number, and only inserts what is absent. File 4 runs it once more, for a company created between the two.
- Its code is the first free one of 1156 to 1159 in that company, under its group 115. **An account of the company's own with the code 1156 is never touched** (rehearsed: the new one took 1157). With none of the four free
  the file stops, names the company, and nothing is applied.
- Each company's log shows two rows for it (the account and its mapping).

| function | md5(prosrc) before | after |
|---|---|---|
| `private.purchase_last_value_event(uuid,uuid[])` | `af338f9afaed26a16415c658f31dee98` | `39fc5277535abc76cdf8d3ad100f0d6d` |
| `public.account_mapping_set(uuid,text,uuid,uuid)` | `05e7ce4edd5ef665f7d3eb4cb618b6aa` | `6b124877cf3256f5c44ce3a05d53db62` |
| `public.branch_upsert(uuid,jsonb)` | `76f78b694efafa3b0287beb7fa6ea518` | `21e5d7e22ae1bd7cf984d63573729a22` |
| `public.opening_stock_undo(uuid,uuid,text)` | `44237cb63a3907558695e9453a172dab` | `60e8f5c7abddf81815d3a343def6989e` |
| `public.purchase_invoice_cancel(uuid,uuid,text)` | `176b8496e56ef8c21a8fc55071327be6` | `03ea4b2552bd4f381d686bf6bdac5beb` |
| `public.purchase_return_post(uuid,jsonb,uuid)` | `8769297d4f6d1856b843e2b1aa6d57f8` | `b68b8e44a679a1118661cecb3438ffda` |
| `public.receipt_note_reverse(uuid,uuid,text,uuid)` | `27ae364120592aaa50f4eea69c0be034` | `32ce671cc1a11e982bfe917605002d75` |
| `public.report_purchases_summary(uuid,jsonb)` | `1814b7391ebfb2dbe20fe858bba27879` | `a0670afb031737a80145cc970fe5db9c` |
| `public.report_tax(uuid,jsonb)` | `fb09c9468c791a3715d728e5997e3ec9` | `8ab0abd99729576cc5b9dd4632a1495f` |

**`purchase_return_post` is changed in five places and nowhere else**, each a condition put before the code that was there, so that an immediate purchase runs it as it did; the rest is added blocks. Each place is marked
`/*T13-3 was "…"*/` in the file, and `scripts/__tests__/t13-bodies.test.mjs` proves that taking the marks away gives back the body of `20270131000004` to the letter: (1) a later purchase
is no longer refused; for an immediate purchase alone, (2) a line of the invoice may come once, (3) the batch must be the invoice's own, (4) what goes back is judged against what was invoiced; and (5) the return line keeps the
batch that was sent when the purchase is a later one.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1 to 4, in order), §3, then the Vercel deploy.
3. **Lock times.** Rehearsed on three companies and a log of 1,000,000 rows (1,006 MB): 52, 11, 14 and 13 ms for the four files. No file touches `audit.log` beyond the rows of the new account, or rewrites a table; file 1 takes
   short exclusive locks on `accounts` and `purchase_returns`. Outside working hours all the same.
4. **The app of today on the new database goes on working.** It has no button for a claim, and returns of a later purchase stay closed on its page. What it can meet only after somebody has recorded a claim from the new app:
   - cancelling an invoice that has a claim: refused, nothing written, with «هذه الصفحة أقدم من النظام … حدّث الصفحة ثم احفظ.»;
   - stopping a branch with an open claim: refused with the sentence it has for open documents, naming the claims;
   - a claim's credit note in the list of returns: its kind has no word there until the page is refreshed; a cancelled one reads as any other;
   - a receipt dated before a claim's cancel: its old sentence says «أُلغيت مطالبة» with the day, no number and no amount.
5. **The new app on a database without these files:** the page of a purchase received later, the list of returns and «المطالبات» cannot be read (the tables and columns are missing). So never deploy first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 158, '20270201000001'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('private.purchase_last_value_event(uuid,uuid[])', 'af338f9afaed26a16415c658f31dee98'),
  ('public.account_mapping_set(uuid,text,uuid,uuid)', '05e7ce4edd5ef665f7d3eb4cb618b6aa'),
  ('public.branch_upsert(uuid,jsonb)', '76f78b694efafa3b0287beb7fa6ea518'),
  ('public.opening_stock_undo(uuid,uuid,text)', '44237cb63a3907558695e9453a172dab'),
  ('public.purchase_invoice_cancel(uuid,uuid,text)', '176b8496e56ef8c21a8fc55071327be6'),
  ('public.purchase_return_post(uuid,jsonb,uuid)', '8769297d4f6d1856b843e2b1aa6d57f8'),
  ('public.receipt_note_reverse(uuid,uuid,text,uuid)', '27ae364120592aaa50f4eea69c0be034'),
  ('public.report_purchases_summary(uuid,jsonb)', '1814b7391ebfb2dbe20fe858bba27879'),
  ('public.report_tax(uuid,jsonb)', 'fb09c9468c791a3715d728e5997e3ec9')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 no name collision: 0 rows
select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname in ('purchase_cost_spreads', 'item_value_shifts', 'purchase_claims', 'purchase_claim_lines', 'purchase_claim_settlements')
union all
select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private') and p.proname in ('purchase_claim_post', 'purchase_claim_settle', 'purchase_claim_cancel',
  'purchase_claim_settlement_cancel', 'purchase_currency_share', 'purchase_value_spread', 'purchase_value_unspread', 'purchase_claim_settlement_issue');

-- P4 the codes the new account may take. A row is no obstacle while one of the four is free in that company; four rows of one company are: STOP
select a.company_id, a.code, a.system_key from public.accounts a where a.code in ('1156', '1157', '1158', '1159') order by 1, 2;

-- P5 every company has the group the account goes under: 0 rows
select c.id from public.companies c where exists (select 1 from public.accounts a where a.company_id = c.id) and not exists (select 1 from public.accounts a where a.company_id = c.id and a.code = '115' and a.is_group);

-- P6 the sizes, and the purchases that gain returns (information). Keep the md5: A5 asks for the same one
select (select count(*) from public.accounts) as accounts, (select count(*) from public.purchase_returns) as returns, (select count(*) from audit.log) as log_rows,
       (select count(*) from public.purchase_invoice_receipts r where r.received_qty > 0) as later_with_goods,
       (select md5(string_agg(to_jsonb(r)::text, '|' order by r.id)) from public.purchase_returns r) as returns_md5;
```

**P7 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. The «before» row is that of a database at `20270201000001`, and equals «after all five» of `apply-t013-2.md`. Different: do not apply until
the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 390 `6ccb8bf0fc1f2082a24e884266551053` | 1932 `45c89b17d8fe241f8688384c86b3c69e` | 410 `822c3daf1a6eb1b79768570c301d83e3` |
| after file 1 | 390 `695b12007219dbc12a2f979d9f51969a` | 2056 `36c77fe3b93a2834fc81e0b979ba3105` | 430 `4274884e22fdfd023fef31bb79ebea95` |
| after file 2 | 393 `d5d0bbfa1b427cb3f663aa40e7ce21ff` | the same | the same |
| after file 3 | 398 `540ee7f67fd1fd29e170d6705f278f1b` | the same | the same |
| after all four | 398 `2d15cd80bc8b1ff9d3b20a2da2cc47d7` | the same | the same |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270202*' --prev 20270201000001 --out /path/outside/the/repo/t013-3-apply --label T013-3
```

Expect exactly 4 lines with the md5 of the first table (about 43, 63, 101 and 81 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`. They set `lock_timeout = '5s'`:
if one fails on a lock, nothing of it was applied; run it again.

Rehearsed on the local harness with these very files, on three companies (one with a purchase half received and an immediate one with a return, one with an account 1156 of its own): file 2 first is refused, an altered text is
refused, all four are applied, a second Run of each is refused, each company has its account, and no return, entry line, stock move or cost of a later purchase differs, but for the new empty columns.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 162, '20270202000004'

-- A2 the nine bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('private.purchase_last_value_event(uuid,uuid[])', '39fc5277535abc76cdf8d3ad100f0d6d'),
  ('public.account_mapping_set(uuid,text,uuid,uuid)', '6b124877cf3256f5c44ce3a05d53db62'),
  ('public.branch_upsert(uuid,jsonb)', '21e5d7e22ae1bd7cf984d63573729a22'),
  ('public.opening_stock_undo(uuid,uuid,text)', '60e8f5c7abddf81815d3a343def6989e'),
  ('public.purchase_invoice_cancel(uuid,uuid,text)', '03ea4b2552bd4f381d686bf6bdac5beb'),
  ('public.purchase_return_post(uuid,jsonb,uuid)', 'b68b8e44a679a1118661cecb3438ffda'),
  ('public.receipt_note_reverse(uuid,uuid,text,uuid)', '32ce671cc1a11e982bfe917605002d75'),
  ('public.report_purchases_summary(uuid,jsonb)', 'a0670afb031737a80145cc970fe5db9c'),
  ('public.report_tax(uuid,jsonb)', '8ab0abd99729576cc5b9dd4632a1495f')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 the new tables: RLS on and forced, no write for the API, nothing for anon: 5 rows, t t f f
select c.relname, c.relrowsecurity, c.relforcerowsecurity, has_table_privilege('authenticated', c.oid, 'INSERT') as ins, has_table_privilege('anon', c.oid, 'SELECT') as anon
  from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname in ('purchase_cost_spreads', 'item_value_shifts', 'purchase_claims', 'purchase_claim_lines', 'purchase_claim_settlements');
-- and empty: 0
select (select count(*) from public.purchase_claims) + (select count(*) from public.purchase_claim_settlements) + (select count(*) from public.purchase_cost_spreads) + (select count(*) from public.item_value_shifts);

-- A4 every company with a chart has the account once, a control and a cost account, with its mapping, and nothing on it: 0 rows
select c.id from public.companies c
  left join public.accounts a on a.company_id = c.id and a.system_key = 'supplier_claims'
 where exists (select 1 from public.accounts x where x.company_id = c.id and x.code = '115')
   and (a.id is null or not a.is_control or not a.is_cost_sensitive or not a.is_active
        or not exists (select 1 from public.account_mappings m where m.company_id = c.id and m.key = 'supplier_claims' and m.account_id = a.id and m.branch_id is null)
        or exists (select 1 from public.journal_lines l where l.company_id = c.id and l.account_id = a.id));

-- A5 no existing return changed: the md5 of P6
select md5(string_agg((to_jsonb(r) - 'cancel_reason' - 'cancel_request_id' - 'cancelled_at' - 'cancelled_by' - 'claim_settlement_id' - 'freight_amount' - 'reversal_entry_id')::text, '|' order by r.id)) from public.purchase_returns r;

-- A6 no function of these is open to anon: 0 rows
select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where (n.nspname = 'public' and p.proname like 'purchase\_claim\_%' and has_function_privilege('anon', p.oid, 'EXECUTE'))
   or (n.nspname = 'private' and p.proname in ('purchase_currency_share', 'purchase_value_spread', 'purchase_value_unspread', 'purchase_claim_settlement_issue') and has_function_privilege('authenticated', p.oid, 'EXECUTE'));
-- A7 = the row «after all four» of P7
```

If an RPC answers PGRST202 run `notify pgrst, 'reload schema';` (harmless).

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. A full invoice of 100 pieces, «استلام لاحق», on credit. Receive 95.
2. «أغلق الباقي»: 5, ناقص, «لم يرد بعد». The invoice says «استُلمت ناقصة (95 من 100)»; «المطالبات» shows the claim, open.
3. «سجّل رد المورد»: وافق on a part. What we owe the supplier goes down by it; the credit note says «إشعار دائن عن مطالبة». Then رفض on the rest: the claim is settled.
4. «ألغِ التسوية» on the refusal, then accept it instead. The trial balance: 1156 and 1144 are 0.
5. «أرجع بضاعة»: 2 of the 95 go back. Try 200: refused before it is sent.
6. Try to cancel the invoice: refused, naming the claim.
7. As a storekeeper on a phone: «المشتريات المنتظرة» and the notes show quantities alone; no claim, no amount.

## 5. Known limits and rollback

- When a claim is cancelled after goods of the same item were bought, sold or moved, part of the amount can stand in the cost of sales instead of the stock, or the other way round. The sum is right.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4, and claims already recorded stay right in the books; they can be answered or cancelled only once the
  new app is back.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
