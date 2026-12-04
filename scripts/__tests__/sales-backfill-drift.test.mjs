// Drift guard: the backfill block of migration 20270112000001 (T004 Task 1, the cash customer) and its copy in the pgTAP test
// (supabase/tests/sales/customers.test.sql, helper tests.sal_run_backfill) must be the same code. CI job db-upgrade runs the
// migration's block (between the BEGIN / END markers); the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');
const MIG = 'supabase/migrations/20270112000001_sales_customers.sql';

function block(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL T004-1 ====\n([\s\S]*?)-- ==== END BACKFILL T004-1 ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL T004-1 markers not found`);
  const body = m[1].match(/(declare[\s\S]*?end \$\$;)/);
  assert.ok(body, `${file}: no declare ... end $$; body between the markers`);
  return body[1];
}

test('the pgTAP copy of the T004 Task 1 backfill is identical to the migration block', () => {
  assert.equal(block(read('supabase/tests/sales/customers.test.sql'), 'test'), block(read(MIG), 'migration'));
});

test('the migration block appears exactly once, after the tables and the onboarding change', () => {
  const text = read(MIG);
  assert.equal(text.split('-- ==== BEGIN BACKFILL T004-1 ====').length, 2);
  assert.ok(text.indexOf('-- ==== BEGIN BACKFILL T004-1 ====') > text.indexOf('create or replace function public.onboarding_create_company'));
});
