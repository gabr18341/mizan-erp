// Drift guard: the backfill block of migration 20261218000001 (T003 Task 1) and its copy in the pgTAP test
// (supabase/tests/inventory/catalog.test.sql, helper tests.inv_run_backfill) must be the same code. CI job db-upgrade runs the
// migration's block (between the BEGIN / END BACKFILL markers); the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');

function block(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL T003-1 ====\n([\s\S]*?)-- ==== END BACKFILL T003-1 ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL T003-1 markers not found`);
  const body = m[1].match(/(declare[\s\S]*?end \$\$;)/);
  assert.ok(body, `${file}: no declare ... end $$; body between the markers`);
  return body[1];
}

test('the pgTAP copy of the T003 Task 1 backfill is identical to the migration block', () => {
  const mig = block(read('supabase/migrations/20261218000001_inv_catalog.sql'), 'migration');
  const tst = block(read('supabase/tests/inventory/catalog.test.sql'), 'test');
  assert.equal(tst, mig);
});

test('the migration block appears exactly once and in the migration only after the tables and the onboarding change', () => {
  const text = read('supabase/migrations/20261218000001_inv_catalog.sql');
  assert.equal(text.split('-- ==== BEGIN BACKFILL T003-1 ====').length, 2);
  assert.ok(text.indexOf('-- ==== BEGIN BACKFILL T003-1 ====') > text.indexOf('create or replace function public.onboarding_create_company'));
});
