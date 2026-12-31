# Applying the T013-2 migrations to production (a purchase received later and in stages, account 1144, receipt notes)

Owner/controller runbook for the five migrations of branch `t013/pr2-receive-later`. Modelled on `docs/ops/apply-t013-1.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270131000001_receipt_state.sql` | `4044fcb0bb238afb5df4820f14a8e97b` | `20270130000002` | `20270131000001` |
| `20270131000002_receipt_engine.sql` | `7789a3fca87f50083253df146964178e` | `20270131000001` | `20270131000002` |
| `20270131000003_receipt_notes.sql` | `bcfd16d508a5dfd5e8327a4905ebcdc8` | `20270131000002` | `20270131000003` |
| `20270131000004_later_purchase.sql` | `0c7f28933183b9ffc5c0bc3feba18957` | `20270131000003` | `20270131000004` |
| `20270131000005_receipt_reports.sql` | `a77eae4f629f3f2405ce312e4d3bf62d` | `20270131000004` | `20270131000005` |

**Ledger counts.** 152 before, 157 after all five.

What they do:

- File 1: the system account **1144 «مشتريات في الطريق»** (key `purchases_in_transit`) in the chart templates and in every existing company; the columns `purchase_invoices.receipt_mode` (`immediate` on every
  existing row), `expected_arrival_date`, `transit_account_id` and `purchase_order_lines.in_transit_qty` (0); four tables (RLS forced, read-only for the API); four private helpers. Safe alone.
- File 2: two bodies of the stock engine that know the new kind of move. Files 3 and 5: the RPCs `receipt_note_post`, `receipt_note_reverse`, `receipt_load`, `report_unreceived_purchases`. File 4: ten bodies.
- **Until file 4 nothing can write a later purchase**, so a stop between two files leaves a working system.
- **Same signatures, owner, security, settings and grants** for the fifteen functions replaced. No existing document, move or entry is changed. An immediate purchase posts what it posted:
  `scripts/db-purchase-compare.sql` (300 generated purchases, in CI).

### The account 1144 in existing companies

- The block `BACKFILL T13-1144` finds the account by its **key**, never by its number, and only inserts what is absent. File 5 runs it once more, for a company created between the two.
- Its code is the first free one of 1144 to 1149 in that company, under its group 114. **An account of the company's own with the code 1144 is never touched.** With none of the six free the file stops, names the
  company, and nothing is applied. Production has 1144 to 1149 free (P4 proves it again).
- Each company's log shows two rows for it (the account and its mapping).

| function | md5(prosrc) before | after |
|---|---|---|
| `private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)` | `31c6e1511b9e1dc788adfdc2818901d6` | `ecdabdb64ac26d641c8f84555aabcd8c` |
| `private.stock_count_figures(uuid,uuid)` | `a4b5a945875c383c7c51f4a28d7a8cb2` | `0b2588eb51127f993c262a130be1c5e3` |
| `public.account_mapping_set(uuid,text,uuid,uuid)` | `a50f0002a0b45bc40c2365842ff8d276` | `05e7ce4edd5ef665f7d3eb4cb618b6aa` |
| `public.branch_upsert(uuid,jsonb)` | `1942bfd6a038c52fd60f3d68dc64f5f5` | `76f78b694efafa3b0287beb7fa6ea518` |
| `public.item_upsert(uuid,jsonb)` | `f2165591416c5ff7074ff58fd233e831` | `95da8afd049672a474b52199f5ee7b4b` |
| `public.purchase_invoice_cancel(uuid,uuid,text)` | `181e88e9dc8a0890bbb64bdd023dfff4` | `176b8496e56ef8c21a8fc55071327be6` |
| `public.purchase_invoice_post(uuid,uuid,uuid)` | `f7e29f76d5bd55bec90850b507b2a5bd` | `0bc2968206bb8211c157604fc61b6ad9` |
| `public.purchase_invoice_save_draft(uuid,jsonb)` | `c355d4b6338cde1c3921b2bb15bc235e` | `44308277ade94ecbfee5ecd8948ad256` |
| `public.purchase_order_from_shortages(uuid,uuid)` | `993b5fa8536d79438fbe133165ba9d70` | `244a53c8cd62b4fde87fef2f7a67824b` |
| `public.purchase_order_save(uuid,jsonb)` | `e1d90c55693cc9e4cdf88a207599243b` | `6a89b3b831a1d66b9f971d4b3ef219ce` |
| `public.purchase_return_post(uuid,jsonb,uuid)` | `6fa979601799449651a16fe2e7998c18` | `8769297d4f6d1856b843e2b1aa6d57f8` |
| `public.report_stock_slips(uuid,jsonb)` | `b315e6698c52f6bc249214cbd8aaae1d` | `8483959c8a0be77b661ea6060ef53f2f` |
| `public.report_stock_valuation(uuid,jsonb)` | `5bf14e53187ba264a19e3a5038fd15ea` | `4d4db5cf8e9a89a9e7a53f71e90d58c6` |
| `public.unit_upsert(uuid,jsonb)` | `cd594c333614e912d238a6d9f7097e2d` | `84b445e85562da9fe17dc3421c945c97` |
| `public.warehouse_upsert(uuid,jsonb)` | `799be249b27f07d7f1e2ee2d291afc95` | `41f9c803c5720515de808164f5191061` |

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2 (files 1 to 5, in order), §3, then the Vercel deploy.
3. **Lock times.** Rehearsed on a log of 1,000,617 rows (960 MB): 55, 11, 13, 46 and 16 ms for the five files. No file touches `audit.log`, builds an index on an existing table or rewrites one; file 1 takes short
   exclusive locks on `accounts`, `purchase_invoices` and `purchase_order_lines` and checks the accounts once. Outside working hours all the same.
4. **The app of today on the new database goes on working.** Its purchases are immediate, as before. What it can meet only after somebody has recorded a later purchase from the new app:
   - saving over a saved purchase that is received later, cancelling one that has receipt notes, a return or a credit on one, editing the items of an order that has one: refused, nothing written, with
     «هذه الصفحة أقدم من النظام … حدّث الصفحة ثم احفظ.»;
   - stopping a warehouse or a branch, or changing an item's base unit, batches or kind, or a unit's fractions, while goods are on the way: refused with the sentence it has for open documents, naming the purchases
     (for a branch it says «المخزن»);
   - posting a **saved** later purchase from its page's own button: posted later, right in the books, and shown as any posted invoice.
5. **The new app on a database without these files: every purchase save is refused** (`receipt_mode` is unknown: «هذه الميزة لم تكتمل بعد على الخادم. حاول بعد قليل.») **and the purchase lists and invoices
   cannot be read** (the columns are missing). So never deploy first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 152, '20270130000002'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one these files were copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)', '31c6e1511b9e1dc788adfdc2818901d6'),
  ('private.stock_count_figures(uuid,uuid)', 'a4b5a945875c383c7c51f4a28d7a8cb2'),
  ('public.account_mapping_set(uuid,text,uuid,uuid)', 'a50f0002a0b45bc40c2365842ff8d276'),
  ('public.branch_upsert(uuid,jsonb)', '1942bfd6a038c52fd60f3d68dc64f5f5'),
  ('public.item_upsert(uuid,jsonb)', 'f2165591416c5ff7074ff58fd233e831'),
  ('public.purchase_invoice_cancel(uuid,uuid,text)', '181e88e9dc8a0890bbb64bdd023dfff4'),
  ('public.purchase_invoice_post(uuid,uuid,uuid)', 'f7e29f76d5bd55bec90850b507b2a5bd'),
  ('public.purchase_invoice_save_draft(uuid,jsonb)', 'c355d4b6338cde1c3921b2bb15bc235e'),
  ('public.purchase_order_from_shortages(uuid,uuid)', '993b5fa8536d79438fbe133165ba9d70'),
  ('public.purchase_order_save(uuid,jsonb)', 'e1d90c55693cc9e4cdf88a207599243b'),
  ('public.purchase_return_post(uuid,jsonb,uuid)', '6fa979601799449651a16fe2e7998c18'),
  ('public.report_stock_slips(uuid,jsonb)', 'b315e6698c52f6bc249214cbd8aaae1d'),
  ('public.report_stock_valuation(uuid,jsonb)', '5bf14e53187ba264a19e3a5038fd15ea'),
  ('public.unit_upsert(uuid,jsonb)', 'cd594c333614e912d238a6d9f7097e2d'),
  ('public.warehouse_upsert(uuid,jsonb)', '799be249b27f07d7f1e2ee2d291afc95')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 no name collision: null, null, null, null, null, null
select to_regclass('public.purchase_line_receipts'), to_regclass('public.purchase_line_costs'), to_regclass('public.purchase_invoice_receipts'), to_regclass('public.receipt_note_line_costs'),
       to_regprocedure('public.receipt_note_post(uuid,jsonb)'), to_regprocedure('public.report_unreceived_purchases(uuid,jsonb)');

-- P4 the codes the new account may take: 0 rows. A row is no obstacle while one of the six is free in that company; six rows of one company are: STOP
select a.company_id, a.code, a.system_key from public.accounts a where a.code in ('1144', '1145', '1146', '1147', '1148', '1149');

-- P5 every company has the group the account goes under: 0 rows
select c.id from public.companies c where exists (select 1 from public.accounts a where a.company_id = c.id) and not exists (select 1 from public.accounts a where a.company_id = c.id and a.code = '114' and a.is_group);

-- P6 the sizes (information)
select (select count(*) from public.accounts) as accounts, (select count(*) from public.purchase_invoices) as purchases, (select count(*) from audit.log) as log_rows;
```

**P7 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies+triggers |
|---|---|---|---|
| before | 381 `67aad49298d99f202f196c110fa7a6f4` | 1887 `f701c72f137f7acde66865e5e1754feb` | 397 `da358fd5e684c5593fd70550c3bba999` |
| after file 1 | 385 `b283603855de8ff1e59c850275b4fc79` | 1932 `45c89b17d8fe241f8688384c86b3c69e` | 410 `822c3daf1a6eb1b79768570c301d83e3` |
| after file 2 | 385 `1e5e6643916396ad4cc30afe5f1bd6f6` | the same | the same |
| after file 3 | 389 `58dbfc562f8f25cb93ea27660ae5ee0e` | the same | the same |
| after file 4 | 389 `cb56b439d6ff812741e9253d0bcf1bec` | the same | the same |
| after all five | 390 `6ccb8bf0fc1f2082a24e884266551053` | the same | the same |

## 2. The apply (self-checking apply files)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270131*' --prev 20270130000002 --out /path/outside/the/repo/t013-2-apply --label T013-2
```

Expect exactly 5 lines with the md5 of the first table (about 36, 44, 45, 278 and 54 KB). Run each WHOLE, in order, each in its own Run: `Success. No rows returned`. They set `lock_timeout = '5s'`:
if one fails on a lock, nothing of it was applied; run it again.

Rehearsed on the local harness with these very files, on three companies: file 2 first is refused, an altered text is refused, all five are applied, a second Run of each is refused, the ledger reads 157, each
company has its account, and the schema dump equals that of a database migrated normally.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 157, '20270131000005'

-- A2 the fifteen bodies: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)', 'ecdabdb64ac26d641c8f84555aabcd8c'),
  ('private.stock_count_figures(uuid,uuid)', '0b2588eb51127f993c262a130be1c5e3'),
  ('public.account_mapping_set(uuid,text,uuid,uuid)', '05e7ce4edd5ef665f7d3eb4cb618b6aa'),
  ('public.branch_upsert(uuid,jsonb)', '76f78b694efafa3b0287beb7fa6ea518'),
  ('public.item_upsert(uuid,jsonb)', '95da8afd049672a474b52199f5ee7b4b'),
  ('public.purchase_invoice_cancel(uuid,uuid,text)', '176b8496e56ef8c21a8fc55071327be6'),
  ('public.purchase_invoice_post(uuid,uuid,uuid)', '0bc2968206bb8211c157604fc61b6ad9'),
  ('public.purchase_invoice_save_draft(uuid,jsonb)', '44308277ade94ecbfee5ecd8948ad256'),
  ('public.purchase_order_from_shortages(uuid,uuid)', '244a53c8cd62b4fde87fef2f7a67824b'),
  ('public.purchase_order_save(uuid,jsonb)', '6a89b3b831a1d66b9f971d4b3ef219ce'),
  ('public.purchase_return_post(uuid,jsonb,uuid)', '8769297d4f6d1856b843e2b1aa6d57f8'),
  ('public.report_stock_slips(uuid,jsonb)', '8483959c8a0be77b661ea6060ef53f2f'),
  ('public.report_stock_valuation(uuid,jsonb)', '4d4db5cf8e9a89a9e7a53f71e90d58c6'),
  ('public.unit_upsert(uuid,jsonb)', '84b445e85562da9fe17dc3421c945c97'),
  ('public.warehouse_upsert(uuid,jsonb)', '41f9c803c5720515de808164f5191061')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- A3 the new tables: RLS on and forced, empty, and no write for the API: 4 rows, t t f f
select c.relname, c.relrowsecurity, c.relforcerowsecurity, has_table_privilege('authenticated', c.oid, 'INSERT') as ins, has_table_privilege('anon', c.oid, 'SELECT') as anon
  from pg_class c where c.oid in ('public.purchase_line_receipts'::regclass, 'public.purchase_line_costs'::regclass, 'public.purchase_invoice_receipts'::regclass, 'public.receipt_note_line_costs'::regclass);

-- A4 every company with a chart has the account once, a control and a cost account, with its mapping, and nothing on it: 0 rows
select c.id from public.companies c
  left join public.accounts a on a.company_id = c.id and a.system_key = 'purchases_in_transit'
 where exists (select 1 from public.accounts x where x.company_id = c.id and x.code = '114')
   and (a.id is null or not a.is_control or not a.is_cost_sensitive or not a.is_active
        or not exists (select 1 from public.account_mappings m where m.company_id = c.id and m.key = 'purchases_in_transit' and m.account_id = a.id and m.branch_id is null)
        or exists (select 1 from public.journal_lines l where l.company_id = c.id and l.account_id = a.id));

-- A5 no purchase changed its kind: 0
select count(*) from public.purchase_invoices where receipt_mode <> 'immediate' or transit_account_id is not null;
-- A6 = the row «after all five» of P7
```

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. «اشتريت بضاعة» with one item: posted as before, the stock rises, its paper prints.
2. A full invoice of 100 pieces, «استلام لاحق», on credit: posted, the supplier is owed, **the stock does not move**; the invoice says «لم تُستلم».
3. «استلم» 40: a note `GRN-`, the stock rises by 40, the invoice says «استُلمت جزئيًا (40 من 100)». Print the note.
4. As a storekeeper on a phone: «المشتريات المنتظرة» shows 60 left; receive them. No price on any screen.
5. The trial balance: 1144 is 0.
6. «ألغِ الإذن» on the second note: 60 are awaited again. Sell one piece of the first forty, then try to cancel the first note: refused, with what is left.
7. Try to cancel the invoice: refused, naming the note.

## 5. Known limits and rollback

- **A return, a credit note and a claim on a later purchase come with the next part.** Until then goods that will never come stay «الباقي»; the form says so before the choice.
- When a receipt note is cancelled and the engine books a shortfall difference, its line says «إلغاء فاتورة شراء» as for a purchase.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.4, and later purchases already recorded stay right in the books.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
