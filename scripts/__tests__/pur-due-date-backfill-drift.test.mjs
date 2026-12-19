// Drift guard: the backfill statement of migration 20270121000002 (M2, the purchase invoice due date) and its copy in the pgTAP test
// (supabase/tests/purchases_invoices/due_date.test.sql, helper tests.pdue_run_backfill) must be the same code. CI job db-upgrade runs the
// migration's statement (between the BEGIN / END markers) again and requires UPDATE 0; the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');
const MIG = 'supabase/migrations/20270121000002_pur_invoice_due_date.sql';
const TEST = 'supabase/tests/purchases_invoices/due_date.test.sql';

function block(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL M2-DUE ====\n([\s\S]*?)-- ==== END BACKFILL M2-DUE ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL M2-DUE markers not found`);
  assert.match(m[1], /^update public\.purchase_invoices i\n/, `${file}: the block is not the one UPDATE statement`);
  assert.equal(m[1].split(';').length, 2, `${file}: the block holds exactly one statement`);
  return m[1];
}

test('the pgTAP copy of the M2 backfill is identical to the migration block', () => {
  assert.equal(block(read(TEST), 'test'), block(read(MIG), 'migration'));
});

test('the migration block appears exactly once, after the column and before its check, with the audit trigger off around it', () => {
  const text = read(MIG);
  assert.equal(text.split('-- ==== BEGIN BACKFILL M2-DUE ====').length, 2);
  const at = text.indexOf('-- ==== BEGIN BACKFILL M2-DUE ====');
  assert.ok(text.indexOf('alter table public.purchase_invoices add column due_date date;') < at);
  assert.ok(text.indexOf('alter table public.purchase_invoices disable trigger audit_purchase_invoices;') < at);
  assert.ok(text.indexOf('alter table public.purchase_invoices enable trigger audit_purchase_invoices;') > at);
  assert.ok(text.indexOf('add constraint purchase_invoices_due_date_check') > at);
});
