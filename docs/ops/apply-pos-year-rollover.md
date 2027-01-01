# Applying the till's new-year migration to production

Owner/controller runbook for the one migration of branch `fix/pos-year-rollover`. Modelled on `docs/ops/apply-t014-overpay.md`. Nothing here is run by CI and every check is read-only. The release order is
`docs/ops/production-deploy.md`. **Applying is the owner's decision.**

| file | md5 of the migration | production before | production after |
|---|---|---|---|
| `20270202000005_pos_year_rollover.sql` | `b63ae023825957c62b382d7537c6827f` | `20270202000004` | `20270202000005` |

**Ledger counts.** Production has one old row, `20261215174432`, with no file in the repository: **162 before, 163 after.**

**The fault.** In a company that has the year 2026 only, every till document dated from 1 January 2027 is refused `PERIOD_CLOSED` (`no_open_period`): a sale, a drawer movement, a shift closed with a difference. A web
document of the new year makes the year, and the tills work from then on. The till's date path never made it.

**What the file does.** `private.first_open_date` gets a new body, same signature, security and grants, its addition between `/*PYR>*/` and `/*<PYR*/`. It and `private.pos_doc_date` become `volatile`, for they can now
write. No table, column, policy, permission or new function, and no row is written. No deploy of the app is needed.

**Until it is applied:** post one true web document dated in 2027 (an expense, a sale). The year is then made.

## 1. Before the apply (read-only)

Stop on any answer that differs from the one written after `--`.

```sql
-- P1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 162, '20270202000004'

-- P2 the bodies this file was made for: 0 rows
select x.fn, md5(p.prosrc) as found, p.provolatile from (values
  ('private.first_open_date(uuid,date)', '55179bc4b9d480d4e383bfe7da4c64b3', 's'),
  ('private.pos_doc_date(uuid,timestamptz)', '454bc91e4e061257d6ce3ec6da26e18d', 's'),
  ('private.ensure_fiscal_year(uuid,date)', 'd3b14c3607d7713a58724291e3ac96f7', 'v')) as x(fn, expected, vol)
  left join pg_proc p on p.oid = to_regprocedure(x.fn)
 where md5(p.prosrc) is distinct from x.expected or p.provolatile::text is distinct from x.vol;

-- P3 information: the companies without this year, and the till documents that wait for it. Keep the answer for §4
select c.id, (select max(f.end_date) from public.fiscal_years f where f.company_id = c.id) as last_day,
       (select count(*) from public.sync_issues s where s.company_id = c.id and s.kind = 'rejected' and s.status = 'open' and s.error_code = 'PERIOD_CLOSED') as waiting
  from public.companies c
 where not exists (select 1 from public.fiscal_years f where f.company_id = c.id and (now() at time zone c.timezone)::date between f.start_date and f.end_date)
    or exists (select 1 from public.sync_issues s where s.company_id = c.id and s.kind = 'rejected' and s.status = 'open' and s.error_code = 'PERIOD_CLOSED');
```

**P4 schema fingerprint.** The query of `docs/ops/apply-t008.md` §3 A2. Before: F1 398 `2d15cd80bc8b1ff9d3b20a2da2cc47d7`. After: F1 398 `21b0b678796b5bffbfc6ffbeeb1528ce`. F2 (2056 `36c77fe3b93a2834fc81e0b979ba3105`)
and F3 (430 `4274884e22fdfd023fef31bb79ebea95`) do not change.

## 2. The apply (self-checking apply file)

```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270202000005_*.sql' --prev 20270202000004 --out /path/outside/the/repo/pos-year-apply --label POS-YEAR
```

Expect exactly 1 line with the md5 of the table above (about 4 KB). Run it WHOLE, in its own Run: `Success. No rows returned`. It is one transaction with `lock_timeout = '5s'`: if it fails on a lock, nothing was applied;
run it again. Replacing a function locks no table; no quiet moment is needed.

Rehearsed on a local database at `20270202000004` with this very file: an altered text is refused, it is applied, a second Run is refused, and the fingerprint is the row «after».

## 3. After the apply (read-only)

```sql
-- A1 ledger
select count(*), max(version) from supabase_migrations.schema_migrations;   -- 163, '20270202000005'

-- A2 the two functions
select proname, md5(prosrc), provolatile, prosecdef, has_function_privilege('authenticated', oid, 'EXECUTE') as auth, has_function_privilege('anon', oid, 'EXECUTE') as anon
  from pg_proc where pronamespace = 'private'::regnamespace and proname in ('first_open_date', 'pos_doc_date') order by 1;
-- first_open_date  8be76a0acf8d1365dad99743ff90bf40  v  t  f  f
-- pos_doc_date     454bc91e4e061257d6ce3ec6da26e18d  v  t  f  f
-- A3 = the row «after» of P4
```

## 4. The documents already refused

**They do not post by themselves**, neither after this file nor after the year is made: a till that sends one again is told of the same open issue. Each waits in «مراجعة نقاط البيع», first tab. Press «أعد المحاولة» on
each, the oldest first and a shift's sales and drawer movements before its close: it is posted on the day it was made. Do not discard one: that sale would never reach the books.

## 5. Known limits and rollback

- **A closed December and no new year yet:** a sale of December uploaded then is refused as before, until the first document of January, from a till or the web, makes the year. Then retry it.
- **A company whose last year is not the one just before** is refused as before.
- **No rollback by migration** (`docs/ops/rollback.md`). A year that was made stays: it is the one the first web document would have made.
- The apply file is built for this commit only: a migration changed afterwards is refused by its md5.
