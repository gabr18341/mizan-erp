# Applying the T012 migrations to production (delivery apart from the invoice)

Owner/controller runbook for the seven migrations of branch `t012/delivery`: a warehouse for each line of a sale, an invoice whose goods are delivered later against
numbered notes, and what is reserved shown beside what is in the warehouse. Modelled on `docs/ops/apply-t008.md`. Nothing here is run by CI and every check is
read-only. The release order (CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| files | production before | production after |
|---|---|---|
| `20270126000001` to `20270126000007` (7 files) | `20270125000001` | `20270126000007` |

**Ledger counts.** The repository holds 138 migration files up to `20270125000001` and 145 with these. Production has one old row, `20261215174432`, with no file in
the repository: **139 before, 146 after**, when T009, T010 and T011 are all applied. If they are not, stop: apply them first.

| # | file | md5 of the migration | what it does |
|---|---|---|---|
| 01 | `20270126000001_delivery_account.sql` | `b7d1457ac6029e6bd526776d2bedfe75` | the account key `inventory_undelivered`: template rows of both charts, one account and one mapping for every company (BACKFILL T12-1143); 1 function |
| 02 | `20270126000002_delivery_tables.sql` | `880cf1067afa90640b965d322a6a5c49` | 6 columns, 8 tables with their policies, the permission `inventory.delivery.post` for three roles; 2 functions |
| 03 | `20270126000003_delivery_engine.sql` | `3da84a08ac34ec7f9fbb0b8675f55b8d` | the stock engine knows reserved goods; 1 function, 5 private helpers |
| 04 | `20270126000004_delivery_guards.sql` | `24c7427f922205501f3eecc6382d502c` | purchases, openings, items, units, warehouses, vouchers and counts respect what is reserved; 8 functions |
| 05 | `20270126000005_delivery_reports.sql` | `4b2ab2b260969e705f7e195249969902` | reports, alerts, the till and the slips register say reserved and available; 11 functions |
| 06 | `20270126000006_delivery_notes.sql` | `9a76768c628e795aa3fdadf6e08dd996` | 4 new RPCs and 3 private helpers |
| 07 | `20270126000007_sales_delivery.sql` | `c8ea242555dadb0fdbee9f64e63f4a0b` | sales, quotes, returns; from here an invoice can be delivered later; the paper of the credit note; the backfill again; 8 functions, 2 private helpers |

The batch adds 4 public RPCs (`scripts/rpc-signatures.json`: 206 to 210) and gives **31 existing functions a new body with the same signature, security and grants**. Each
is the latest body with its additions marked `/*T12>*/ … /*<T12*/`; `scripts/__tests__/t12-bodies.test.mjs` proves that nothing else in them moved.

**Business rows written:** file 01 inserts, for every company that has a chart, one account and one mapping. No existing row changes, no entry is posted and no balance moves.

## 0. Order, and when

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production.
3. The seven files **in order, one Run per file** (§2), then §3. **All of them BEFORE the Vercel deploy.** The new app reads columns that do not exist before file 02.
4. **Every gap is safe, file by file.** The app now in production never asks for a later delivery, so nothing is reserved until the new app is deployed. Where nothing of an item is
   reserved in a warehouse, the new bodies ask no new question: an issue is judged on the balance of its own batch, as today, also in a company that was switched from «negative
   allowed» to «refused» and still has a batch below zero (`scripts/db-immediate-compare.sh`: no difference over 246 sales, 100 returns, 22 cancels and 97 refusals in three companies, one
   of them that case). Two things do change before the deploy: from file 05 the reports carry new keys the old app ignores, and from file 07 an invoice gets a note number (next point).
5. **Files 02 and 07 need a quiet moment** (nobody confirming a sale, a return, a quote or a stock document).
   - **File 02** adds a column to `sales_invoices`, `sales_invoice_lines`, `sales_quote_lines`, `sales_return_lines` and `sales_returns`, and replaces a check on `stock_moves`. On the three
     line tables it also adds a foreign key (`warehouse_id` to `warehouses`), checked at once, and builds an index. It is one transaction: those six tables are locked, **for reading too**, from the statement that touches
     each to the end of the file. **Writing also waits**, reading does not, on the tables the new foreign keys point at: `warehouses`, `branches`, `companies`, `customers`, `items`,
     `batches` and `journal_entries`; so no document of any kind is saved during those moments. Screens of sales and stock wait and then go on; nothing is lost. Measured on the local year of data (102,000 invoices, 910,000 lines, 1,040,000 stock
     moves): 0.7 s for the whole file.
   - **File 03** validates the new check on `stock_moves`: it reads the whole table once (0.3 s there), and reading and writing go on beside it.
   - **File 07**: from it on, every back-office invoice also gets a delivery note number.
   - Every file sets `lock_timeout = '5s'`: a file that waits longer than that for a lock fails whole; run it again. The limit is on waiting for a lock, not on holding it.
6. The Supabase advisors (security, performance), then the smoke test of §4.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 139, '20270125000001'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = a function that is not the one these files were copied from. STOP: applying would undo that change.
select x.file, x.fn, x.expected, md5(p.prosrc) as found
  from (values
  ('1', 'account_mapping_set(uuid,text,uuid,uuid)', 'edd56e0046b77f4642d3980c9f187060'),
  ('2', 'role_override_set(uuid,text,text,boolean)', 'f12aae1039a7f25fc181ebde58da49d3'),
  ('2', 'private.audit_strip(jsonb)', '2506238d52c5c4dfbd08b703da94b6ff'),
  ('3', 'private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)', 'e155b0495158af32c3eed7737275009c'),
  ('4', 'purchase_return_post(uuid,jsonb,uuid)', 'ae5086d290297bbbcd966c2db98de5b9'),
  ('4', 'purchase_invoice_cancel(uuid,uuid,text)', 'c58f0c24abedc5e5bede27ee70299872'),
  ('4', 'opening_stock_undo(uuid,uuid,text)', '8d6d927d3c16e939f34a869f772bcc29'),
  ('4', 'item_upsert(uuid,jsonb)', '3012081bf2c6130e36b6ac9180c947ba'),
  ('4', 'unit_upsert(uuid,jsonb)', '82e7fe2f9c85c351317359569b0dc771'),
  ('4', 'warehouse_upsert(uuid,jsonb)', '07e22b36a5a330b23f003919bd62d109'),
  ('4', 'stock_voucher_post(uuid,uuid,uuid)', '431db89b1435af297f3fe51708cdcd57'),
  ('4', 'stock_count_post(uuid,uuid)', '66624639d35e8f03637119c7a974314c'),
  ('5', 'report_stock_balances(uuid,jsonb)', '40ff4d6df659ff8265138337fc35eea1'),
  ('5', 'report_stock_valuation(uuid,jsonb)', 'd9c48c62c3b3103ab8862a4f54c659ba'),
  ('5', 'report_item_card(uuid,jsonb)', '0e9ba916a8c97587551187d0f7fc79dc'),
  ('5', 'report_low_stock(uuid,jsonb)', '9e682a23fddb1fc41576b116b388e3c7'),
  ('5', 'alerts_counts(uuid,jsonb)', '8d00fe8349f8fe5873e373da82f063b3'),
  ('5', 'purchase_order_from_shortages(uuid,uuid)', '7e5b83e2fb341566788d5132895ddae1'),
  ('5', 'report_negative_stock(uuid,jsonb)', '1bed1be97e87ea7a6073a0cdb37645d4'),
  ('5', 'report_item_profitability(uuid,jsonb)', 'ffde38ec6dfbf6d99a78be7685d33d7d'),
  ('5', 'report_slow_moving(uuid,jsonb)', '7382101797be0431cb25e031c00c9b10'),
  ('5', 'pos_bootstrap(uuid,uuid)', '4c10c4c50ff2b4e5913e4305a0f40ac2'),
  ('5', 'report_stock_slips(uuid,jsonb)', 'aae97edb302ed84ace75236a4e155a4f'),
  ('7', 'private.sales_doc_lines(uuid,jsonb,numeric,boolean,uuid,uuid,text,numeric,boolean)', 'b333bf5482cb4c05561b66e0cf80ec1f'),
  ('7', 'sales_invoice_save_draft(uuid,jsonb)', '0d8bd6b7ca1b750ea78bd3ba309046f4'),
  ('7', 'sales_quote_save(uuid,jsonb)', 'b27583884513d0d029b5b62daeab88a6'),
  ('7', 'sales_quote_to_invoice(uuid,uuid)', '23fb651cb2303b10b892588a6e1682c6'),
  ('7', 'private.sales_invoice_post_core(uuid,uuid,jsonb,jsonb)', '9a8cc87d91664f1c9b81f209e60ed667'),
  ('7', 'sales_invoice_cancel(uuid,uuid,text)', 'a434aa4cf998de9a44cab8f9fc17c901'),
  ('7', 'sales_return_post(uuid,jsonb,jsonb)', 'e915b1d751c55a43c3bf29f102d5e4c9'),
  ('7', 'private.document_view_build(uuid,text,uuid)', 'd14222584bb97259eb5c975c9b361e8b')) as x(file, fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- P3 no name collisions, the 4 public and the 11 private functions that are new: 0 rows. `create or replace` would overwrite one of the same name without a word
select pronamespace::regnamespace, proname from pg_proc where proname in ('delivery_note_post', 'delivery_note_reverse', 'delivery_load', 'report_undelivered_sales',
  'assert_available', 'delivery_note_guard', 'delivery_note_issue', 'delivery_note_json', 'delivery_reader', 'delivery_state_refresh', 'item_pool_moves', 'later_return_alloc',
  'line_warehouse_errors', 'reservation_move', 'stock_available');
select tablename from pg_tables where schemaname = 'public' and tablename in ('stock_reserved', 'sales_line_reservations', 'sales_line_reservation_costs', 'stock_reservation_moves',
  'stock_reservation_move_costs', 'delivery_notes', 'delivery_note_lines', 'sales_invoice_deliveries');

-- P4 AN ACCOUNT OF THE COMPANY'S OWN UNDER 1143. Information, not a stop: ours then takes the next free code up to 1149 and theirs is not touched. Tell the accountant which code it took.
select c.id, c.name, a.code, a.name_ar, a.system_key, a.is_active
  from public.accounts a join public.companies c on c.id = a.company_id
 where a.code between '1143' and '1149' and length(a.code) = 4 order by c.name, a.code;
-- P4b a company with all seven codes taken: file 01 refuses to run. 0 rows, or free one first.
select company_id from public.accounts where code in ('1143', '1144', '1145', '1146', '1147', '1148', '1149') group by company_id having count(*) = 7;

-- P5 who may sell below zero (for §5): the companies where a sale may take goods reserved for another customer, with a warning
select id, name from public.companies where coalesce((settings ->> 'allow_negative_stock')::boolean, true);

-- P6 the figures to compare after
select a.company_id, a.system_key, round(sum(l.debit - l.credit), 2) as balance
  from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
 where a.system_key in ('inventory', 'cogs') group by 1, 2 order by 1, 2;
```

**P7 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2; the row «none» of the table in §2. Different: do not apply until the difference is found.

## 2. The apply (self-checking apply files)

Each apply file is one `do` block: the migration's text byte for byte, the guards, `execute`, and the ledger row, in one transaction. It applies whole or not at all, and refuses a
second Run, an altered or cut text, and a wrong order.

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270126*.sql' --prev 20270125000001 --out /path/outside/the/repo/t012-apply --label T012
```

Expect exactly 7 lines with the md5 of the table above. Run each WHOLE, in its own Run: `Success. No rows returned`. Their sizes are about 19, 27, 49, 163, 86, 43 and 241 KB. If the
editor refuses the size of 04 or 07, run that same file with `psql -v ON_ERROR_STOP=1 -f`; do not cut it. If an RPC answers PGRST202 afterwards: `notify pgrst, 'reload schema';`.

**If it stops between two files**, do not repeat §1. A file that failed left nothing of itself. Read `select count(*), max(version) from supabase_migrations.schema_migrations;`, find
the row, and check the rest of it. The whole row agrees: run the next file. Any part does not: something else changed the database; stop.

| applied | P1 count, last | F1 functions | F2 columns | F3 policies and triggers |
|---|---|---|---|---|
| none | 139, `20270125000001` | 360 `89875833552282083386f1f6d2e05af3` | 1752 `72966a28e17dff9aa580285a0b5febc9` | 361 `4ba4a92eb925f56d66c179653c6a95f6` |
| 01 | 140, `…01` | 360 `c4875b6600e89eb9d71144a322c2579c` | the same | the same |
| 02 | 141, `…02` | 361 `c017a6df6084895bbd9edd41bd2989ac` | 1848 `91b902e0779165addc49be66bbd613b6` | 389 `4e9ddb8a61a1b2c37f60fff4ccce1792` |
| 03 | 142, `…03` | 366 `d15e41b15ec56a94cfecf895fa9d462e` | the same | the same |
| 04 | 143, `…04` | 366 `6293f1cf43f67d002b5550c5431d8f72` | the same | the same |
| 05 | 144, `…05` | 366 `5436e6653a0e7cd81cd2abbc832f8119` | the same | the same |
| 06 | 145, `…06` | 373 `9677b686b53b7ab4cd6f08ea27e23d47` | the same | the same |
| 07 | 146, `…07` | 375 `c299b73b3c6fd8cfe85402fb04965493` | the same | the same |

Rehearsed on the local harness with these very files: file 02 first is refused, an altered text is refused, the seven applied in order (under 0.2 s each on an empty database), a second Run is
refused, and the fingerprint equals a database migrated normally.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 146, '20270126000007'

-- A2 the redefined functions, as P2 with the new bodies: 0 rows
select x.file, x.fn, x.expected, md5(p.prosrc) as found
  from (values
  ('1', 'account_mapping_set(uuid,text,uuid,uuid)', 'a50f0002a0b45bc40c2365842ff8d276'),
  ('2', 'role_override_set(uuid,text,text,boolean)', 'bc1a1ec475205691233da3a87bb3e60c'),
  ('2', 'private.audit_strip(jsonb)', '764cf873371b327e90d50e43d6c7aca4'),
  ('3', 'private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)', '31c6e1511b9e1dc788adfdc2818901d6'),
  ('4', 'purchase_return_post(uuid,jsonb,uuid)', '0afb37754385e4b820c0258089add217'),
  ('4', 'purchase_invoice_cancel(uuid,uuid,text)', '25fee05fd3c8f6099233bce8cf8d8eb9'),
  ('4', 'opening_stock_undo(uuid,uuid,text)', '44237cb63a3907558695e9453a172dab'),
  ('4', 'item_upsert(uuid,jsonb)', 'f2165591416c5ff7074ff58fd233e831'),
  ('4', 'unit_upsert(uuid,jsonb)', 'cd594c333614e912d238a6d9f7097e2d'),
  ('4', 'warehouse_upsert(uuid,jsonb)', '3280df880abed2e882470005d821f26b'),
  ('4', 'stock_voucher_post(uuid,uuid,uuid)', 'b854522c7800378037dec2d6bce11376'),
  ('4', 'stock_count_post(uuid,uuid)', '045663863674991d05ec7fdba282532f'),
  ('5', 'report_stock_balances(uuid,jsonb)', 'e24a53618bf15a37f01bb182009c4953'),
  ('5', 'report_stock_valuation(uuid,jsonb)', '5bf14e53187ba264a19e3a5038fd15ea'),
  ('5', 'report_item_card(uuid,jsonb)', 'b3378d8e8913af0a71a45f964cfb4ba9'),
  ('5', 'report_low_stock(uuid,jsonb)', 'd2f0a7ce2262ee82bd3ae6ad462d3517'),
  ('5', 'alerts_counts(uuid,jsonb)', '8100c6976a4c41457641a1d19b08536a'),
  ('5', 'purchase_order_from_shortages(uuid,uuid)', '993b5fa8536d79438fbe133165ba9d70'),
  ('5', 'report_negative_stock(uuid,jsonb)', '7da576a379cfd5f00bbee3a73c49b797'),
  ('5', 'report_item_profitability(uuid,jsonb)', '6bd8c966c5704f1109e1bc5ffd6cae64'),
  ('5', 'report_slow_moving(uuid,jsonb)', 'dabf6a786556a2f6a43b332dfa118c66'),
  ('5', 'pos_bootstrap(uuid,uuid)', '2dad54310105b6a2fa9056c5da5f67c3'),
  ('5', 'report_stock_slips(uuid,jsonb)', 'cfcfa8339e26c55af5e45d06e9a44991'),
  ('7', 'private.sales_doc_lines(uuid,jsonb,numeric,boolean,uuid,uuid,text,numeric,boolean)', 'baba4ca99d708b1712216df91bd02976'),
  ('7', 'sales_invoice_save_draft(uuid,jsonb)', 'd62b7afec36dee9a29f986a42530de16'),
  ('7', 'sales_quote_save(uuid,jsonb)', 'd62e19342a681b8b8c41aa30b1ef6b4d'),
  ('7', 'sales_quote_to_invoice(uuid,uuid)', '4c086938bce08b2830814948f7d6d741'),
  ('7', 'private.sales_invoice_post_core(uuid,uuid,jsonb,jsonb)', 'd1d41a785ca5624d92c52b795488b3f2'),
  ('7', 'sales_invoice_cancel(uuid,uuid,text)', '47c743d6e4dbac4d225fb4705d97b16b'),
  ('7', 'sales_return_post(uuid,jsonb,jsonb)', '319913050973ec5c0f7e0719d8f58b18'),
  ('7', 'private.document_view_build(uuid,text,uuid)', '497a822b2bf5bbb2e263faa6a5c9736d')) as x(file, fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- A3 the new RPCs: a session, never anon
select proname, md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where proname in ('delivery_note_post', 'delivery_note_reverse', 'delivery_load', 'report_undelivered_sales') order by 1;
-- delivery_load             d7fd4e4b11540b8326630ccd10a12ac1  t  t  f
-- delivery_note_post        a38af32219ad46b354cb79902705ef78  t  t  f
-- delivery_note_reverse     572a8e8074ceeed2437ebea214eb499f  t  t  f
-- report_undelivered_sales  73c6a9bc4c702872cba344ace51196bd  t  t  f

-- A4 every company with a chart has the account and its mapping: 0 rows
select c.id, c.name from public.companies c
 where exists (select 1 from public.accounts a where a.company_id = c.id and a.system_key = 'inventory')
   and not exists (select 1 from public.accounts a join public.account_mappings m on m.company_id = a.company_id and m.account_id = a.id
                    where a.company_id = c.id and a.system_key = 'inventory_undelivered');
-- A5 where it is not 1143 (P4): tell those companies' accountant
select company_id, code from public.accounts where system_key = 'inventory_undelivered' and code <> '1143';
-- A6 = P6 (plus what was sold meanwhile). A7 = the last row of the table in §2.
-- A8 at any later time, 0 rows: account 1143 is, for each company, the cost of what its warehouses hold for customers
select r.company_id, r.held, coalesce(b.bal, 0) as account
  from (select company_id, sum(reserved_value) as held from public.sales_line_reservation_costs group by 1) r
  left join (select l.company_id, sum(l.credit - l.debit) as bal from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
              where a.system_key = 'inventory_undelivered' group by 1) b on b.company_id = r.company_id
 where r.held <> coalesce(b.bal, 0);
```

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. A sale delivered at once: confirmed as before. Its page lists its stock slip with a `DN-` number.
2. A sale «تسليم لاحق» of 3 of an item: the invoice says «لم تُسلَّم»; the item's page says 3 reserved, and the quantity in the warehouse has not changed.
3. «سلِّم» 2 of them: the note prints with «الباقي» 1 and no price. The invoice says «سُلِّمت جزئياً (2 من 3)».
4. «مبيعات لم تُسلَّم» shows the 1 left. As a storekeeper: the same line, with no price and no link to the invoice.
5. Reverse the note with a reason: 3 are reserved again. Deliver 2 again.
6. «ألغِ الباقي»: a credit note «إلغاء ما لم يُسلَّم» of 1; the report is empty, and A8 gives 0 rows.

## 5. Known limits and rollback

- **Where selling below zero is allowed (P5)**, an immediate sale, a transfer or a voucher may take goods reserved for a customer; it says so. The delivery then takes the balance below zero.
- **The cost of a cancelled rest that was sold below zero** goes back at its real cost, as every return does. Closed: the accountant's decision of 25 December 2026 (question Q1). The
  invoice's cost instead would not be a change of this place alone: the return of an immediate sale would have to change with it, or the same goods would come back at two costs.
- **A till sale has no numbered note**; its shift slip stands for it. The note of an invoice delivered at once is not reversed alone: cancel or return the invoice.
- **Returns recorded while an item is below zero** can leave a small residue on the cost of sales. It is older than this release and the same for immediate sales. Since what is reserved
  counts as sold, «cancel the rest» can meet it too while the goods are still in the warehouse: ten here and twelve sold for later is «two below zero» to the cost, though nothing left.
- **A note is dated on or after the day an earlier note of its lines was reversed** (`before_reversal`), and so is a cancelled rest: a reversal is dated the day it is made, and an older
  date would take the same goods out of 1143 twice on the days between. To correct a note of last month: reverse it and deliver again, both dated today.
- **A later sale of goods that have all expired** is posted where the company blocks expired sales, with the warning `STOCK_EXPIRED`; its delivery is refused until good stock comes.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: the old screens show a later invoice as a posted one, and what is reserved stays
  correct, but notes cannot be issued until the new app is back.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
