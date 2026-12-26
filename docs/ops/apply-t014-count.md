# Applying the T014-1 migration to production (a stock count compares with the book at the moment each line was counted)

Owner/controller runbook for the one migration of branch `t014/count`. Modelled on `docs/ops/apply-t012.md`. Nothing here is run by CI and every check is read-only. The release order
(CI, apply, merge, deploy, smoke) is `docs/ops/production-deploy.md`. **Applying is the owner's decision, at release time.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270127000001_count_at_counting.sql` | `20dfc5594364ff57a43cf8a5c8feadbc` | `20270126000007` | `20270127000001` |

**Ledger counts.** The repository holds 145 migration files up to `20270126000007` and 146 with this one. Production has one old row, `20261215174432`, with no file in the repository:
**146 before, 147 after.**

What it does: it gives **5 existing functions a new body with the same signature, security and grants** (`stock_count_record`, `stock_count_post`, `private.pos_doc_apply`,
`sync_issue_resolve`, `alerts_counts`), and adds 2 public RPCs (`scripts/rpc-signatures.json`: 210 to 212) and 2 private readers. Each redefined body is the latest one with its additions
marked `/*T14>*/ … /*<T14*/`; `scripts/__tests__/t14-bodies.test.mjs` proves that nothing else in them moved, and that the file holds nothing but functions.
**No table, column, index, policy or permission changes, and no row is written.** Counts already posted are not touched.

## 0. Order, and when

1. CI green on the final commit. Then a dump (`docs/ops/backup-restore.md` §1).
2. §1 on production, §2, §3. **Before the Vercel deploy**: the new count screens call the two new RPCs.
3. No quiet moment is needed: replacing a function locks no table. A call already running finishes with the old body.
4. The app now in production goes on working after the apply. Its count review still shows the old figure (counted less the book now) while the post already uses the new rule; the owner makes
   no count until the release is complete, so nobody meets this.
5. The Supabase advisors (security, performance), then the smoke test of §4.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 146, '20270126000007'

-- P2 THE REDEFINITION PRE-CHECK: 0 rows. A row = a function that is not the one this file was copied from. STOP: applying would undo that change.
select x.fn, x.expected, md5(p.prosrc) as found
  from (values
  ('stock_count_record(uuid,uuid,jsonb)', 'ffb41739a9fd1747ffd790282c128b72'),
  ('stock_count_post(uuid,uuid)', '045663863674991d05ec7fdba282532f'),
  ('private.pos_doc_apply(uuid,public.pos_terminals,text,jsonb,uuid,uuid,uuid)', 'c091a70bbc63611ea26d3d3be038c7c1'),
  ('sync_issue_resolve(uuid,uuid,text,jsonb,text)', '95a7d72e528b63d021e8d00b72ce6707'),
  ('alerts_counts(uuid,jsonb)', '8100c6976a4c41457641a1d19b08536a')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- P3 no name collision: 0 rows
select pronamespace::regnamespace, proname from pg_proc where proname in ('stock_count_review', 'stock_count_late_sales', 'stock_count_figures', 'stock_count_late');

-- P4 information: the counts still open. They go on after the apply and post by the new rule
select c.name, k.number, k.status, k.started_at from public.stock_counts k join public.companies c on c.id = k.company_id where k.status in ('in_progress', 'submitted') order by 4;

-- P5 the figures to compare after: a function is replaced, so nothing may move but what is sold meanwhile
select a.company_id, a.system_key, round(sum(l.debit - l.credit), 2) as balance
  from public.journal_lines l join public.accounts a on a.company_id = l.company_id and a.id = l.account_id
 where a.system_key in ('inventory', 'inventory_adjust') group by 1, 2 order by 1, 2;
```

**P6 schema fingerprint (controller).** The query of `docs/ops/apply-t008.md` §3 A2; the row «before» of this table. Different: do not apply until the difference is found.

| | F1 functions | F2 columns | F3 policies and triggers |
|---|---|---|---|
| before | 375 `c299b73b3c6fd8cfe85402fb04965493` | 1848 `91b902e0779165addc49be66bbd613b6` | 389 `4e9ddb8a61a1b2c37f60fff4ccce1792` |
| after | 379 `d2f3bf432b7cf21fe8241563e504f3c2` | the same | the same |

## 2. The apply (self-checking apply file)

One `do` block: the migration's text byte for byte, the guards, `execute`, and the ledger row, in one transaction. It applies whole or not at all, and refuses a second Run, an altered or cut
text, and a wrong order.

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270127*.sql' --prev 20270126000007 --out /path/outside/the/repo/t014-apply --label T014
```

Expect exactly 1 line with the md5 of the table above (about 74 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It sets `lock_timeout = '5s'`: if it fails on a lock, nothing
was applied; run it again. If an RPC answers PGRST202 afterwards: `notify pgrst, 'reload schema';`.

Rehearsed on the local harness with this very file on a database at `20270126000007`: an altered text is refused, it is applied in well under a second, a second Run is refused, and the
fingerprint equals a database migrated normally.

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 147, '20270127000001'

-- A2 the redefined functions, as P2 with the new bodies: 0 rows
select x.fn, x.expected, md5(p.prosrc) as found
  from (values
  ('stock_count_record(uuid,uuid,jsonb)', '0c80a04e97ad3c7a4fc66034de120582'),
  ('stock_count_post(uuid,uuid)', '10f3b2a68337f773928f312ba0407c16'),
  ('private.pos_doc_apply(uuid,public.pos_terminals,text,jsonb,uuid,uuid,uuid)', 'f892d08054d0c059c496c1e6ac0d920c'),
  ('sync_issue_resolve(uuid,uuid,text,jsonb,text)', '2b66048b7e5c224bba4fa7af149161f5'),
  ('alerts_counts(uuid,jsonb)', '9dd7376cca4862af06ed42f62abff9ab')) as x(fn, expected)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected;

-- A3 the new functions: the public ones for a session, never anon; the private ones for nobody
select pronamespace::regnamespace as schema, proname, md5(prosrc), prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where proname in ('stock_count_review', 'stock_count_late_sales', 'stock_count_figures', 'stock_count_late') order by 1, 2;
-- public   stock_count_late_sales  0d74ca9189262a946bb619d5f3379b98  t  t  f
-- public   stock_count_review      3b02f7d350cbf18bf0d0ff87dc8fe4e8  t  t  f
-- private  stock_count_figures     a4b5a945875c383c7c51f4a28d7a8cb2  t  f  f
-- private  stock_count_late        4401294fc948c53a1d5ba7e0c5c2e5ff  t  f  f

-- A4 = P5 (plus what was posted meanwhile). A5 = the row «after» of the table in §1.
```

## 4. Smoke test after the deploy (owner, production, the test merchant account, never a real company)

Take an item with 100 in the main warehouse (or read its balance and count 2 less).

1. Start a count of that item. Type 98 and leave the box: «حُفظ» appears without pressing a button. Type 97, then 98 again: it stays 98 after the page is opened again.
2. Sell 21 of it. Send the count for review and open it: the difference is -2, «تحرّك بعد العدّ» is -21, and «الرصيد بعد الاعتماد» is 77.
3. Post it. The item's balance is 77, and the count's entry is a loss of 2 only.
4. On a till with an open shift: switch the internet off and sell 1. Count the item (one less than the book) and send it for review: the review names the till that has not uploaded. Post anyway.
5. Switch the internet on and let the till upload: the sale is accepted, and in a new tab the bell shows «جرد يحتاج تصحيحاً».
6. Follow it, press «صحّح الجرد», count the item and post: the balance is right and the alert is gone.

## 5. Known limits and rollback

- **The moment of counting is the moment of saving.** A number typed long after the item was counted takes the later moment. The screen says so and saves each line by itself.
- The cure of every wrong figure below is the same: count the item again in a new count. Those that a test can hold are pinned as they are in `supabase/tests/t14_count/count.test.sql`.
- **Three cases the server cannot tell apart from their opposite** (`cnt_02`):
  1. a device clock set ahead with an *offline* sale made before the counting (90 for a shelf of 95);
  2. a device clock behind with a sale made after the counting and uploaded before the post (98 for a shelf of 77). The till refuses to sell when its clock is more than 30 minutes behind the
     last server time it heard, so in practice this is a sale made within that many minutes after the line;
  3. goods already on the shelf whose document is entered after the counting and dated the *same* day (120 for a shelf of 110). The review shows them under «تحرّك بعد العدّ».
- **A cancellation or a reversal is a correction of the record** (owner, 26 Dec 2026): it takes the moment of what it cancels. So when a document is cancelled or reversed *after* its item was counted and
  the goods **really moved** without a return document, the count is off by them, on either side: goods that came back (a sales invoice, a delivery note, a transfer or a write-off) give 90 for a
  shelf of 100 (`cnt_13`), and goods that left (a purchase cancelled and really sent back) give 110 for a shelf of 100. The review names
  these items before the post («أُلغيت حركة واحدة بعد عدّ أصنافها»). Goods that come back or go back are recorded with a **return**, which keeps its own moment.
- **A cancellation after the POST** of a document that was wrong on paper only: the count already took the error off, and the cancellation takes it off again (90 for a shelf of 100; `cnt_13`).
  It is as it was before T014. Cancel wrong documents before the count is posted.
- **A late till sale that is cancelled** keeps its alert until someone closes it or a new count is posted: whether its goods came back is for a person to see.
- **A till clock a few minutes behind and the alert.** A sale made after a posted count is not reported when the till's own last uploads show how far its clock is behind (three of the last 20,
  within a minute of each other, up to 30 minutes; `cnt_14`). A till with fewer uploads, or one whose clock has just changed, can still raise a false alert; closing it is enough. The other
  way round, **a real late sale can be missed, by up to 30 minutes before the line was counted**. The proof reads only the last 20 uploads within 7 days, so a till with a *right* clock whose
  uploads in that window were all made offline looks like a slow one when its three quickest took the same time within a minute, by coincidence (the review reproduced a sale made 11 minutes
  before the line, with no alert). When the till sold online in that window, the quickest upload is a matter of seconds, and so is what can be missed. The same holds for the former lag when
  a slow clock was put right and nothing was uploaded since.
- **A till that is online and sells nothing** uploads nothing, so it can be named before a post though nothing is missing. It is a warning, never a refusal.
- **A shift opened offline** is unknown to the server, so its till is not named before the post; the alert after the upload covers it.
- **The balance after a post can be below zero**: 8 counted, then more than 8 sold. The post says `NEGATIVE_STOCK`; the count or a sale is wrong.
- **No rollback by migration** (`docs/ops/rollback.md`). The app can go back in Vercel at any time: the old count screens work with the new functions, but show the old figure in the review and
  not the alert.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5. Build it again, and take the values of this page again.
