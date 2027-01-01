# Applying the order of tied debts to production

Owner/controller runbook for the one migration of branch `fix/open-items-tie` (YR-1). Modelled on `docs/ops/apply-pos-year-rollover.md`. Nothing here is run by CI and every check is read-only. The release order is
`docs/ops/production-deploy.md`. **Applying is the owner's decision.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270204000001_open_items_tie.sql` | `12fb8eaeeb25f5295a3cd13b986b2c4f` | `20270203000006` | `20270204000001` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **169 before, 170 after.**

**The fault.** An opening balance and an invoice of one customer (or supplier) with the same date and the same due date: a payment goes to the opening first, but the list of what is owed put the two in the order of random
ids. So the list could show the invoice as paid and the opening as owed, and the next payment then allocated nothing to the invoice: the party owes 0 and the invoice stays open on its own page. Two invoices of one day
with money on account had the same chance. The total owed, the balance, the statement and the ledger were right. The aging too, but for one case: a party
without payment terms whose opening has no due date. An opening without a due date is never overdue, an invoice without one is from its own date, so which was «paid» also chose the overdue figure, and with it the
«overdue» alert. The credit check of a sale is not touched: it counts a due date only. After the file the opening is paid first, every time: such a party may show as overdue from that moment, rightly.

**What the file does.** `private.customer_open_items` and `private.supplier_open_items` order as the payment plans do: due date (none last), date, a debt that is not an invoice before an invoice, posting time, number, id.
The additions stand between `/*YR1>*/` and `/*<YR1*/`. Same signature, security and grants. No table, column, policy, permission or new function, and no row is written. No deploy of the app is needed.

## 1. Before the apply (read-only)

Stop on any answer of P1, P2, P4 or P5 that differs from the one written here. P3 does not stop the apply.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 169, '20270203000006'

-- P2 the bodies this file was made for, and the plans it follows: 0 rows
select x.fn, md5(p.prosrc) as found from (values
  ('private.customer_open_items(uuid,uuid,uuid[])', 'e4e2c1f10fbb1ff80ea9ae11fb6b3c27'),
  ('private.supplier_open_items(uuid,uuid,uuid[])', 'f0682d9a9ecfca2bba461e276e2c859f'),
  ('public.customer_receipt_post(uuid,jsonb)', '6fb86193f73e15321a73be2b2c199b4e'),
  ('public.supplier_payment_post(uuid,jsonb)', 'c17e7aa6e08f90052eec56ed4d2e35d8')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- P3 invoices whose own page shows more open than the list of debts says is owed. Keep the answer for §4
with it as (
  select 'customer' as side, c.id as company_id, o.customer_id as party_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.amount, o.owed
    from public.companies c cross join lateral private.customer_open_items(c.id) o
  union all
  select 'supplier', c.id, o.supplier_id, o.kind, o.doc_id, o.doc_date, o.due_date, o.amount, o.owed
    from public.companies c cross join lateral private.supplier_open_items(c.id) o)
select t.side, t.company_id, t.party_id, t.doc_id, t.doc_date, t.due_date, t.amount as open_on_its_page, t.owed as listed,
       (select sum(x.owed) from it x where x.side = t.side and x.party_id = t.party_id and x.kind not in ('credit', 'advance')) as party_owes,
       exists (select 1 from it x where x.side = t.side and x.party_id = t.party_id and x.doc_id <> t.doc_id and x.kind <> 'advance'
                                    and x.doc_date = t.doc_date and x.due_date is not distinct from t.due_date) as tied
  from it t
 where t.kind = 'invoice' and t.owed < t.amount
 order by tied desc, t.side, t.company_id, t.party_id, t.doc_id;

-- P4 parties whose open items do not add up to their ledger: 0 rows, before and after
select 'customer' as side, k.company_id, k.id as party_id, private.customer_balance(k.company_id, k.id) as ledger, coalesce(x.net, 0) as listed
  from public.customers k
  left join (select c.id as company_id, o.customer_id as party_id, sum(case when o.kind = 'credit' then -o.owed else o.owed end) as net
               from public.companies c cross join lateral private.customer_open_items(c.id) o group by 1, 2) x on x.company_id = k.company_id and x.party_id = k.id
 where private.customer_balance(k.company_id, k.id) <> coalesce(x.net, 0)
union all
select 'supplier', s.company_id, s.id, coalesce(l.bal, 0), coalesce(x.net, 0)
  from public.suppliers s
  left join (select j.company_id, j.party_id, sum(case when p.currency = 'SDG' then j.credit - j.debit when j.currency <> 'USD' then 0 when j.credit > 0 then j.amount_currency else -j.amount_currency end) as bal
               from public.journal_lines j join public.suppliers p on p.company_id = j.company_id and p.id = j.party_id where j.party_type = 'supplier' group by 1, 2) l
         on l.company_id = s.company_id and l.party_id = s.id
  left join (select c.id as company_id, o.supplier_id as party_id, sum(case when o.kind = 'advance' then -o.owed else o.owed end) as net
               from public.companies c cross join lateral private.supplier_open_items(c.id) o group by 1, 2) x on x.company_id = s.company_id and x.party_id = s.id
 where coalesce(l.bal, 0) <> coalesce(x.net, 0);
```

**Reading P3.** No row: nothing to look at. `tied = false`: money on account (an advance, a return) that covers the invoice without naming it; this is by design and has nothing to do with this file. `tied = true`: another
debt has the same date and due date, so the fault may have touched it; `party_owes = 0` is the finished case, which the file does not change (§4).

**P5 schema fingerprint.** The query of `docs/ops/apply-t008.md` §3 A2. Before: F1 410 `723d207dcd0529ec3345f4660ffae380`. After: F1 410 `c78fd8fb7eb5f76eb256fe9f34845be1`. F2 (2102 `637c4e5e39fe1bbbc7e05a084bfe516c`)
and F3 (444 `d5b706f7c3603fe4a48591b6ef6e0f6f`) do not change.

## 2. The apply (self-checking apply file)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270204000001_*.sql' --prev 20270203000006 --out /path/outside/the/repo/open-items-tie-apply --label OPEN-ITEMS-TIE
```

Expect exactly 1 line with the md5 of the table above (about 24 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It is one transaction with `lock_timeout = '5s'`: if it fails on a lock, nothing was applied;
run it again. Replacing a function locks no table; no quiet moment is needed.

Rehearsed on a local database at `20270203000006` with this very file: an altered text is refused, it is applied, a second Run is refused, and the fingerprint is the row «after».

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 170, '20270204000001'

-- A2 the two functions
select proname, md5(prosrc), provolatile, prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where pronamespace = 'private'::regnamespace and proname in ('customer_open_items', 'supplier_open_items') order by 1;
-- customer_open_items  ce533ce46dc654e4e50ab26d1956dcf6  s  t  f  f
-- supplier_open_items  b4a1ce7ae051a29791b221608a4ab058  s  t  f  f
-- A3 = the row «after» of P5     A4 = P4 again: 0 rows     A5 = P3 again, for §4
```

## 4. Payments made before the file

Nothing is rewritten: no allocation, voucher or entry changes.

- **The party still owes something:** the list now shows the opening as the one being paid, and the next payment goes where the list says. Nothing to do. Such a row may leave P3 by itself.
- **The party owes nothing and its invoice is still open on its page** (`tied = true`, `party_owes = 0`): it stays so. The books are right; only that page is not. If the owner wants it put right, cancel the LAST payment of
  that party on its own page and record it again with the same date, box and amount: it then allocates to the invoice. Tried on a local copy, for a customer with two receipts; with
  more payments after the tie, look at the case first. Cancelling writes a reversal entry, so it is the owner's choice, case by case,
  and not for a closed period.

## 5. Known limits and rollback

- The items of `report_ar_aging` and `report_ap_aging` for one party are still sent in the order of due date, date, id. Each figure in them is the one of the list; only which of two tied rows stands higher is by id.
- **No rollback by migration** (`docs/ops/rollback.md`). The two earlier bodies are in `20270113000018_sales_ar_aging_perf.sql` and `20270121000002_pur_invoice_due_date.sql`; putting them back brings the chance back.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5.
