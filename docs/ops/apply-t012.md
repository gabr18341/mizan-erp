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
| 03 | `20270126000003_delivery_engine.sql` | `6e078d1f78d306b607b908980bee3382` | the stock engine knows reserved goods; 1 function, 5 private helpers |
| 04 | `20270126000004_delivery_guards.sql` | `24c7427f922205501f3eecc6382d502c` | purchases, openings, items, units, warehouses, vouchers and counts respect what is reserved; 8 functions |
| 05 | `20270126000005_delivery_reports.sql` | `0778509d726997c42be8e0c898c4ad42` | reports, alerts, the till and the slips register say reserved and available; 11 functions |
| 06 | `20270126000006_delivery_notes.sql` | `4459a7853e0b2e38589e19212928f1e4` | 4 new RPCs and 3 private helpers |
| 07 | `20270126000007_sales_delivery.sql` | `ccbab9661a0781ee6a91d90b5c81389a` | sales, quotes, returns; from here an invoice can be delivered later; the paper of the credit note; the backfill again; 8 functions, 2 private helpers |

The batch adds 4 public RPCs (`scripts/rpc-signatures.json`: 206 to 210) and gives **31 existing functions a new body with the same signature, security and grants**. Each
is the latest body with its additions marked `/*T12>*/ … /*<T12*/`; `scripts/__tests__/t12-bodies.test.mjs` proves that nothing else in them moved.

**Business rows written:** file 01 inserts, for every company that has a chart, one account and one mapping. No existing row changes, no entry is posted and no balance moves.

## 0. Order, and when

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production.
3. The seven files **in order, one Run per file** (§2), then §3. **All of them BEFORE the Vercel deploy.** The new app reads columns that do not exist before file 02.
4. **Every gap is safe.** The app now in production never asks for a later delivery, so nothing is reserved until the new app is deployed, and with nothing reserved each new
   body answers as the old one did (`scripts/db-immediate-compare.sh`: no difference over 167 sales, 63 returns, 14 cancels and 66 refusals).
5. **File 07 needs a quiet moment** (a few seconds with nobody confirming a sale): from it on, every back-office invoice also gets a delivery note number.
   File 02 replaces a check on `stock_moves`, which reads the whole table once under a lock. Every file sets `lock_timeout = '5s'`: a file that cannot get its lock fails whole; run it again.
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

-- P3 no name collisions: 0 rows
select proname from pg_proc where proname in ('delivery_note_post', 'delivery_note_reverse', 'delivery_load', 'report_undelivered_sales', 'reservation_move', 'item_pool_moves');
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

Expect exactly 7 lines with the md5 of the table above. Run each WHOLE, in its own Run: `Success. No rows returned`. Their sizes are about 19, 27, 48, 163, 84, 41 and 239 KB. If the
editor refuses the size of 04 or 07, run that same file with `psql -v ON_ERROR_STOP=1 -f`; do not cut it. If an RPC answers PGRST202 afterwards: `notify pgrst, 'reload schema';`.

**If it stops between two files**, do not repeat §1. A file that failed left nothing of itself. Read `select count(*), max(version) from supabase_migrations.schema_migrations;`, find
the row, and check the rest of it. The whole row agrees: run the next file. Any part does not: something else changed the database; stop.

| applied | P1 count, last | F1 functions | F2 columns | F3 policies and triggers |
|---|---|---|---|---|
| none | 139, `20270125000001` | 360 `89875833552282083386f1f6d2e05af3` | 1752 `72966a28e17dff9aa580285a0b5febc9` | 361 `4ba4a92eb925f56d66c179653c6a95f6` |
| 01 | 140, `…01` | 360 `c4875b6600e89eb9d71144a322c2579c` | the same | the same |
| 02 | 141, `…02` | 361 `c017a6df6084895bbd9edd41bd2989ac` | 1848 `91b902e0779165addc49be66bbd613b6` | 389 `4e9ddb8a61a1b2c37f60fff4ccce1792` |
| 03 | 142, `…03` | 366 `6c8f10888d344bd2d335098faf54461e` | the same | the same |
| 04 | 143, `…04` | 366 `b2b6b413fe73b434659c08b6ba13716d` | the same | the same |
| 05 | 144, `…05` | 366 `4e00aebb1ec93f97c3efc4452d62a5c1` | the same | the same |
| 06 | 145, `…06` | 373 `ccb85275304a117ce6e1dcd3ad8390f7` | the same | the same |
| 07 | 146, `…07` | 375 `7febca32bf97dfee7f76d4055922071a` | the same | the same |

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
  ('3', 'private.apply_stock_move(uuid,uuid,uuid,uuid,uuid,numeric,numeric,text,text,uuid,uuid,timestamp with time zone,numeric)', 'b09c3e9a3d0ad5ef697d48095a200917'),
  ('4', 'purchase_return_post(uuid,jsonb,uuid)', '0afb37754385e4b820c0258089add217'),
  ('4', 'purchase_invoice_cancel(uuid,uuid,text)', '25fee05fd3c8f6099233bce8cf8d8eb9'),
  ('4', 'opening_stock_undo(uuid,uuid,text)', '44237cb63a3907558695e9453a172dab'),
  ('4', 'item_upsert(uuid,jsonb)', 'f2165591416c5ff7074ff58fd233e831'),
  ('4', 'unit_upsert(uuid,jsonb)', 'cd594c333614e912d238a6d9f7097e2d'),
  ('4', 'warehouse_upsert(uuid,jsonb)', '3280df880abed2e882470005d821f26b'),
  ('4', 'stock_voucher_post(uuid,uuid,uuid)', 'b854522c7800378037dec2d6bce11376'),
  ('4', 'stock_count_post(uuid,uuid)', '045663863674991d05ec7fdba282532f'),
  ('5', 'report_stock_balances(uuid,jsonb)', '92595b190d9d814867a6c089461ea226'),
  ('5', 'report_stock_valuation(uuid,jsonb)', '2f7bbc562071bbbcd6655dd05b340600'),
  ('5', 'report_item_card(uuid,jsonb)', 'b3378d8e8913af0a71a45f964cfb4ba9'),
  ('5', 'report_low_stock(uuid,jsonb)', 'd2f0a7ce2262ee82bd3ae6ad462d3517'),
  ('5', 'alerts_counts(uuid,jsonb)', '8100c6976a4c41457641a1d19b08536a'),
  ('5', 'purchase_order_from_shortages(uuid,uuid)', '993b5fa8536d79438fbe133165ba9d70'),
  ('5', 'report_negative_stock(uuid,jsonb)', '1ffb14354fb4fc593a71d4d1be7f904b'),
  ('5', 'report_item_profitability(uuid,jsonb)', '6bd8c966c5704f1109e1bc5ffd6cae64'),
  ('5', 'report_slow_moving(uuid,jsonb)', 'dabf6a786556a2f6a43b332dfa118c66'),
  ('5', 'pos_bootstrap(uuid,uuid)', '2dad54310105b6a2fa9056c5da5f67c3'),
  ('5', 'report_stock_slips(uuid,jsonb)', 'f2a295d5c73878d78a5fa7c509fef1ad'),
  ('7', 'private.sales_doc_lines(uuid,jsonb,numeric,boolean,uuid,uuid,text,numeric,boolean)', 'baba4ca99d708b1712216df91bd02976'),
  ('7', 'sales_invoice_save_draft(uuid,jsonb)', 'd62b7afec36dee9a29f986a42530de16'),
  ('7', 'sales_quote_save(uuid,jsonb)', 'd62e19342a681b8b8c41aa30b1ef6b4d'),
  ('7', 'sales_quote_to_invoice(uuid,uuid)', '4c086938bce08b2830814948f7d6d741'),
  ('7', 'private.sales_invoice_post_core(uuid,uuid,jsonb,jsonb)', 'c894ca7142ba90c9a7bcc38089a3b7f4'),
  ('7', 'sales_invoice_cancel(uuid,uuid,text)', '47c743d6e4dbac4d225fb4705d97b16b'),
  ('7', 'sales_return_post(uuid,jsonb,jsonb)', 'befb53fb1a19f3fe903dc283413e51c4'),
  ('7', 'private.document_view_build(uuid,text,uuid)', '497a822b2bf5bbb2e263faa6a5c9736d')) as x(file, fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- A3 the new RPCs: a session, never anon
select proname, md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where proname in ('delivery_note_post', 'delivery_note_reverse', 'delivery_load', 'report_undelivered_sales') order by 1;
-- delivery_load             d7fd4e4b11540b8326630ccd10a12ac1  t  t  f
-- delivery_note_post        f99f6d273199c2c721ee38a7da721a46  t  t  f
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
- **The cost of a cancelled rest that was sold below zero** goes back at its real cost, as a return does (the owner's question Q1). The choice is one expression, marked «Q1» in
  `private.later_return_alloc`; the other answer is a one-line migration.
- **A till sale has no numbered note**; its shift slip stands for it. The note of an invoice delivered at once is not reversed alone: cancel or return the invoice.
- **Returns recorded while an item is below zero** can leave a small residue on the cost of sales. It is older than this release and the same for immediate sales.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: the old screens show a later invoice as a posted one, and what is reserved stays
  correct, but notes cannot be issued until the new app is back.
- The apply files are built for this commit only: a migration changed afterwards is refused by its md5. Build them again, and take the values of this page again.
