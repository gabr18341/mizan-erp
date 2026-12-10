// Drift guard: the backfill block of migration 20270113000001 (N5 item 1, O37: allow_negative_stock = false where the key is absent) and its copy in
// the pgTAP test (supabase/tests/nav/n5_stock.test.sql, helper tests.n5_run_backfill) must be the same statement. CI job db-upgrade runs the
// migration's block (between the BEGIN / END markers) a second time and expects UPDATE 0; the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');
const MIG = 'supabase/migrations/20270113000001_inv_negative_stock_default.sql';

function statement(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL N5-1 ====\n([\s\S]*?)-- ==== END BACKFILL N5-1 ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL N5-1 markers not found`);
  const body = m[1].match(/^(update public\.companies c\n[\s\S]*?;)$/m);
  assert.ok(body, `${file}: no "update public.companies c ... ;" statement between the markers`);
  return body[1];
}

test('the pgTAP copy of the N5-1 backfill is identical to the migration block', () => {
  assert.equal(statement(read('supabase/tests/nav/n5_stock.test.sql'), 'test'), statement(read(MIG), 'migration'));
});

test('the migration block appears exactly once, after the onboarding change, and touches only companies without the key', () => {
  const text = read(MIG);
  assert.equal(text.split('-- ==== BEGIN BACKFILL N5-1 ====').length, 2);
  assert.ok(text.indexOf('-- ==== BEGIN BACKFILL N5-1 ====') > text.indexOf('create or replace function public.onboarding_create_company'));
  assert.match(statement(text, 'migration'), /where not \(c\.settings \? 'allow_negative_stock'\);$/);
});
