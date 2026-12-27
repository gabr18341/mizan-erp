# Applying the T014-4 migration to production (a posted sales invoice is cancelled from its page)

Owner/controller runbook for the one migration of branch `t014/invoice-cancel`. Modelled on `docs/ops/apply-t014-audit.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270129000001_sales_invoice_cancel_page.sql` | `d0985266fb1283485411913bcb8409a7` | `20270128000002` | `20270129000001` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **149 before, 150 after**.

What it does: it gives **two existing functions a new body with the same signature, owner, security and grants**. Each is its latest body with its additions marked `/*T14-4>*/ … /*<T14-4*/`;
`scripts/__tests__/t14-invoice-cancel-bodies.test.mjs` proves that nothing else in them moved and that the file holds nothing else. **No table, column, index, policy, permission or new function,
and no row is written or changed.**

- `cash_checked_post` knows one more action, `sales_invoice_cancel`: the money paid at the sale is asked about when it takes the box or the bank below zero.
- `sales_invoice_cancel` refuses the posted sale of a till (`IN_USE {reason: 'pos_sale'}`): only a return undoes it.

What a cancel does, as it did before this file (the owner should know it when the button appears):

- **It is dated today**, whatever the invoice's date. An invoice of a closed month can be cancelled if today's period is open; its month's figures stay and today's carry the reversal.
- **A dollar invoice is reversed at its own original rate**, not at today's.
- **Money the customer paid «على الحساب»**, not allocated to this invoice, stays as his credit. A receipt allocated to it must be cancelled first.

## 0. Order, and when: THE DATABASE FIRST

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2, §3, then the Vercel deploy. No quiet moment is needed: replacing a function locks no table, and a call already running finishes with the old body.
3. **The app of today on the new database goes on working**: it cancels drafts only, and a draft is cancelled as before. No screen of it calls what changed.
4. **The new app on a database without this file**: the button shows, and every cancel is refused with «حدث خطأ غير متوقع» (the action is unknown); nothing is recorded. So do not deploy first.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 149, '20270128000002'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = the function is not the one this file was copied from. STOP: applying would undo that change.
select x.fn, md5(p.prosrc) as found from (values
  ('public.cash_checked_post(uuid,text,jsonb,jsonb)', '02ad4eb6abe2e9fc479463445c29c3bd'),
  ('public.sales_invoice_cancel(uuid,uuid,text)', '47c743d6e4dbac4d225fb4705d97b16b')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn) where md5(p.prosrc) is distinct from x.expected;

-- P3 till sales already cancelled (information): they stay as they are and are read as before
select count(*) from public.sales_invoices where origin = 'pos' and status = 'cancelled';
```

**P4 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2. Different: do not apply until the difference is found.

| F1 functions | |
|---|---|
| before | 379 `52ff2d366742b7e6fbc19e4bbc72b3e0` |
| after | 379 `a3ab74b768a5723483c982cc7d3675e0` |

F2 (1848 `91b902e0779165addc49be66bbd613b6`) and F3 (389 `4e9ddb8a61a1b2c37f60fff4ccce1792`) are the same before and after.

## 2. The apply (self-checking apply file)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270129000001_*.sql' --prev 20270128000002 --out /path/outside/the/repo/t014-cancel-apply --label T014-4
```

Expect exactly 1 line with the md5 of the table above (about 22 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It sets `lock_timeout = '5s'`: if it fails on a lock, nothing was
applied; run it again.

Rehearsed on a local database with this very file: an altered text is refused, it is applied whole, and a second Run is refused.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 150, '20270129000001'

-- A2 the two functions: the new bodies, and the same rights
select proname, md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where oid in ('public.cash_checked_post(uuid,text,jsonb,jsonb)'::regprocedure, 'public.sales_invoice_cancel(uuid,uuid,text)'::regprocedure) order by 1;
-- cash_checked_post     e643129730e596222d55d7b59beaff8b  t  t  f
-- sales_invoice_cancel  83fe895168ed8723738876a3286c4087  t  t  f
-- A3 = the row «after» of P4
```

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

1. Post a small cash sale, open it, «ألغِ الفاتورة»: the button in the dialog is off until a reason is written. Confirm. The page says why, who and when, and the list says «ملغاة».
2. The same after spending the money of the box: «الرصيد لا يكفي» with the figures. «ارجع»: the invoice still stands and the reason is still there.
3. A credit sale with a receipt for it: the dialog says to cancel the receipt first.
4. A till's sale: no button, and the line «فاتورة نقطة بيع: لا تُلغى من هنا، سجّل مرتجعاً.».

## 5. Known limits and rollback

- **It warns, it does not control.** `sales_invoice_cancel` can still be called by itself, and then nothing is asked about the box.
- **Goods that a posted count counted after the sale are warned of, not refused** (the owner's decision). Not shown for an invoice delivered later (it moved no goods itself), nor for an item counted before the sale.
- **The quote an invoice came from stays «converted»**: it does not become an invoice a second time.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: it is then as in §0.3.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5. Build it again, and take the values of this page again.
