// Drift guard: the backfill statements of migration 20270121000007 (M7, the party snapshot of a document) and their copy in the pgTAP test
// (supabase/tests/party_snapshot/helpers.test.sql, helper tests.psn_run_backfill) must be the same code. CI job db-upgrade runs the migration's
// block (between the BEGIN / END markers) again and requires seven "UPDATE 0"; the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');
const MIG = 'supabase/migrations/20270121000007_party_snapshot.sql';
const TEST = 'supabase/tests/party_snapshot/helpers.test.sql';
const CI = '.github/workflows/ci.yml';
const TABLES = ['sales_invoices', 'sales_returns', 'sales_quotes', 'purchase_invoices', 'purchase_returns', 'purchase_orders', 'vouchers'];

function block(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL M7-SNAP ====\n([\s\S]*?)-- ==== END BACKFILL M7-SNAP ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL M7-SNAP markers not found`);
  return m[1];
}

test('the pgTAP copy of the M7 backfill is identical to the migration block', () => {
  assert.equal(block(read(TEST), 'test'), block(read(MIG), 'migration'));
});

test('the block is exactly seven UPDATE statements, one per document table, in order, each filling only rows without a snapshot', () => {
  const b = block(read(MIG), 'migration');
  const statements = b.split(';').map((s) => s.trim()).filter(Boolean);
  assert.equal(statements.length, TABLES.length);
  statements.forEach((s, i) => {
    assert.match(s, new RegExp(`^update public\\.${TABLES[i]} d\\n`), `statement ${i + 1} updates ${TABLES[i]}`);
    assert.match(s, /d\.party_snapshot is null/, `statement ${i + 1} fills only a document without a snapshot (idempotent)`);
  });
});

test('the migration block appears once, after the triggers, with each table\'s triggers off around it', () => {
  const text = read(MIG);
  assert.equal(text.split('-- ==== BEGIN BACKFILL M7-SNAP ====').length, 2);
  const at = text.indexOf('-- ==== BEGIN BACKFILL M7-SNAP ====');
  const end = text.indexOf('-- ==== END BACKFILL M7-SNAP ====');
  for (const t of TABLES) {
    assert.ok(text.indexOf(`create trigger party_snapshot before insert or update on public.${t} `) < at, `${t}: the trigger exists before the block`);
    const off = text.lastIndexOf(`alter table public.${t} disable trigger party_snapshot`, at);
    const on = text.indexOf(`alter table public.${t} enable trigger party_snapshot`, end);
    assert.ok(off !== -1 && off < at, `${t}: its triggers are off before the block`);
    assert.ok(on > end, `${t}: and on again after it`);
  }
});

test('CI job db-upgrade runs the block again and requires seven "UPDATE 0"', () => {
  const ci = read(CI);
  assert.match(ci, /BEGIN BACKFILL M7-SNAP/);
  assert.match(ci, /20270121000007_party_snapshot\.sql/);
  assert.match(ci, /grep -c '\^UPDATE 0\$'.*= 7/);
});
