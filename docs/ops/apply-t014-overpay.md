# Applying the T014-3 migration to production (paying a supplier more than he is owed needs an explicit yes)

Owner/controller runbook for the one migration of branch `t014/supplier-overpay`. Modelled on `docs/ops/apply-t014-count.md`. Nothing here is run by CI and every check is read-only. The
release order (CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270128000001_supplier_overpay.sql` | `7a241dc0962e40a110af41e459cf0d74` | `20270127000001` | `20270128000001` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **147 before, 148 after.**

What it does: it gives **3 existing functions a new body with the same signature, security and grants** (`private.voucher_post_core`, `supplier_payment_post`, `cash_checked_post`). Each is its
latest body with its additions marked `/*T14-3>*/ … /*<T14-3*/`; `scripts/__tests__/t14-overpay-bodies.test.mjs` proves that nothing else in them moved and that the file holds nothing
else. **No table, column, index, policy, permission or new function, and no row is written.** Payments already posted are not touched.

**Independent of T014-5 (`audit-lines`).** Neither needs the other's functions. The apply file wants the ledger's last version to be the one before it, so the one that is released **second**
is renumbered above the first at its rebase, and its page is built again. Never insert a ledger row by hand.

## 0. Order, and when

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2, §3, then the Vercel deploy. No quiet moment is needed: replacing a function locks no table, and a call already running finishes with the old body.
3. **Between the apply and the deploy the app of today goes on working.** A payment up to what is owed, and «مقدّم على حسابه» of any amount, are as before. A payment above the debt in the
   two other modes is refused and nothing is recorded; the old app has no sentence for it and shows its general «القيمة غير صالحة — صحّحها» under the amount. The way out until the deploy:
   lower the amount, or choose «مقدّم على حسابه».
4. The new app on the old database (a rolled back database does not happen, §5): the yes is an unknown key there, ignored, and the payment is posted as before.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 147, '20270127000001'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = a function that is not the one this file was copied from. STOP: applying would undo that change.
select x.fn, x.expected, md5(p.prosrc) as found
  from (values
  ('private.voucher_post_core(uuid,uuid,timestamptz,timestamptz)', '0744a06d11af87956d1cdd72d85fc6d6'),
  ('supplier_payment_post(uuid,jsonb)', '1c99dc3c53a05ee2d916cb6094221fd7'),
  ('cash_checked_post(uuid,text,jsonb,jsonb)', 'a19f99d94da61dcc560c28ce31ee6098')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- P3 information: drafts that pay a supplier. One above his debt will be refused when it is posted, until a yes comes with it
select count(*) from public.vouchers where status = 'draft' and type = 'payment' and party_type = 'supplier';
```

**P4 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2; the row «before» of this table. Different: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies and triggers |
|---|---|---|---|
| before | 379 `d2f3bf432b7cf21fe8241563e504f3c2` | 1848 `91b902e0779165addc49be66bbd613b6` | 389 `4e9ddb8a61a1b2c37f60fff4ccce1792` |
| after | 379 `6371320bb0c3f54a5a9655334c5ead72` | the same | the same |

## 2. The apply (self-checking apply file)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270128000001_*.sql' --prev 20270127000001 --out /path/outside/the/repo/t014-overpay-apply --label T014-3
```

Expect exactly 1 line with the md5 of the table above (about 59 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It sets `lock_timeout = '5s'`: if it fails on a lock, nothing
was applied; run it again.

Rehearsed on the local harness with this very file on a database at `20270127000001`: an altered text is refused, it is applied in well under a second, a second Run is refused, and the
fingerprint equals a database migrated normally.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 148, '20270128000001'

-- A2 the three functions: the new bodies, and the same rights
select pronamespace::regnamespace as schema, proname, md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where proname in ('voucher_post_core', 'supplier_payment_post', 'cash_checked_post') order by 2;
-- public   cash_checked_post      02ad4eb6abe2e9fc479463445c29c3bd  t  t  f
-- public   supplier_payment_post  c17e7aa6e08f90052eec56ed4d2e35d8  t  t  f
-- private  voucher_post_core      ffbb7f88e9093b6d7f6861ef7eead44c  t  f  f
-- A3 = the row «after» of P4
```

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. Post a purchase of 1,000 on credit from a test supplier. Open «سدّد» for him and write 9,000: the question says «علينا له الآن 1,000», «الزيادة 8,000 دفعة مقدمة؟».
2. «ارجع»: nothing is recorded, 9,000 stays in the box, and the sentence under it says why.
3. «سدّد» again, then «نعم، دفعة مقدمة»: recorded, and the message names the 8,000 that stayed on his account (the figure the server answered with). His statement closes at -8,000.
4. Choose «مقدّم على حسابه» with 500: no question about a surplus.
5. Cancel the two vouchers in Accounts > Vouchers.

## 5. Known limits and rollback

- **What is owed is the lesser of two figures**: what is open in the payer's branches, and what the whole company owes the supplier in net. So a member of one branch who pays a debt of
  another is asked, though the company owes it; and one who pays a debt of his own branch that another branch's box has already settled (an opening, an invoice covered by an advance, an
  invoice returned in part) is asked before it is paid twice. The question then tells him that the company owes less than his branch shows, not why.
- **Pounds paid to a dollar supplier** (API or a voucher that names the invoices; the form does not name them): the named dollars count up to the net dollars owed. $100 named with $30
  returned is a debt of $70, 185,500 pounds at 2,650, and 265,000 is 79,500 too much.
- **A yes covers any surplus up to its figure.** `confirm_surplus` 200.51 on a surplus of 200.50 is accepted, 200.49 is asked again. What is recorded is the payment, never the figure of the yes.
- **The log says that a yes was given, not how much**: the `post` row of the voucher carries `surplus_confirmed: true`. Who may read the supplier's account finds the figure in the voucher.
- **A customer's receipt above his debt is not asked about** (owner, 26 Dec 2026: later).
- **A member without the cost view or without the right to pay suppliers**, who posts a payment voucher to a supplier, is asked every time and told no figure. No screen of the app writes such a
  voucher; it is the API's way.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.3.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5. Build it again, and take the values of this page again.
