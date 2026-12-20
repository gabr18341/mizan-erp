// Drift guard: the backfill statement of migration 20270121000005 (M5, the customer type) and its copy in the pgTAP test
// (supabase/tests/sales_customer_identity/customer_identity.test.sql, helper tests.cli_run_backfill) must be the same code. CI job db-upgrade
// runs the migration's statement (between the BEGIN / END markers) again and requires UPDATE 0; the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');
const MIG = 'supabase/migrations/20270121000005_sales_customer_identity.sql';
const TEST = 'supabase/tests/sales_customer_identity/customer_identity.test.sql';

function block(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL M5-TYPE ====\n([\s\S]*?)-- ==== END BACKFILL M5-TYPE ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL M5-TYPE markers not found`);
  assert.match(m[1], /^update public\.customers c\n/, `${file}: the block is not the one UPDATE statement`);
  assert.equal(m[1].split(';').length, 2, `${file}: the block holds exactly one statement`);
  return m[1];
}

test('the pgTAP copy of the M5 backfill is identical to the migration block', () => {
  assert.equal(block(read(TEST), 'test'), block(read(MIG), 'migration'));
});

test('the migration block appears exactly once, after the nullable column and before NOT NULL, with the audit trigger off around it', () => {
  const text = read(MIG);
  assert.equal(text.split('-- ==== BEGIN BACKFILL M5-TYPE ====').length, 2);
  const at = text.indexOf('-- ==== BEGIN BACKFILL M5-TYPE ====');
  assert.ok(text.indexOf('alter table public.customers add column customer_type text;') < at);
  assert.ok(text.indexOf('alter table public.customers disable trigger audit_customers;') < at);
  assert.ok(text.indexOf('alter table public.customers enable trigger audit_customers;') > at);
  assert.ok(text.indexOf('alter column customer_type set not null') > at);
});
