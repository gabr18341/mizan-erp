// Drift guard: the backfill statements of migration 20270122000001 (T7-A1, the seller of a document as it was issued) and their copy in the
// pgTAP test (supabase/tests/seller_snapshot/helpers.test.sql, helper tests.ssn_run_backfill) must be the same code. CI job db-upgrade runs the
// migration's block (between the BEGIN / END markers) again and requires six "UPDATE 0"; the pgTAP test runs the copy. No database needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const read = (p) => readFileSync(fileURLToPath(new URL(p, root)), 'utf8');
const MIG = 'supabase/migrations/20270122000001_seller_snapshot.sql';
const TEST = 'supabase/tests/seller_snapshot/helpers.test.sql';
const CI = '.github/workflows/ci.yml';
const TABLES = ['sales_invoices', 'sales_returns', 'sales_quotes', 'purchase_orders', 'vouchers', 'payroll_runs'];
// the triggers each table has off around the block (party_snapshot_seller, party_snapshot where it exists, the guard where it exists, audit)
const OFF = {
  sales_invoices: ['party_snapshot_seller', 'party_snapshot', 'sales_invoices_guard', 'audit_sales_invoices'],
  sales_returns: ['party_snapshot_seller', 'party_snapshot', 'sales_returns_guard', 'audit_sales_returns'],
  sales_quotes: ['party_snapshot_seller', 'party_snapshot', 'sales_quotes_guard', 'audit_sales_quotes'],
  purchase_orders: ['party_snapshot_seller', 'party_snapshot', 'audit_purchase_orders'],
  vouchers: ['party_snapshot_seller', 'party_snapshot', 'vouchers_guard', 'audit_vouchers'],
  payroll_runs: ['party_snapshot_seller', 'audit_payroll_runs'],
};

function block(text, file) {
  const m = text.match(/-- ==== BEGIN BACKFILL A1-SELLER ====\n([\s\S]*?)-- ==== END BACKFILL A1-SELLER ====/);
  assert.ok(m, `${file}: BEGIN/END BACKFILL A1-SELLER markers not found`);
  return m[1];
}

test('the pgTAP copy of the A1-SELLER backfill is identical to the migration block', () => {
  assert.equal(block(read(TEST), 'test'), block(read(MIG), 'migration'));
});

test('the block is exactly six UPDATE statements, one per document table, in order, each filling only rows without a seller snapshot', () => {
  const b = block(read(MIG), 'migration');
  const statements = b.split(';').map((s) => s.trim()).filter(Boolean);
  assert.equal(statements.length, TABLES.length);
  statements.forEach((s, i) => {
    assert.match(s, new RegExp(`^update public\\.${TABLES[i]} d\\n`), `statement ${i + 1} updates ${TABLES[i]}`);
    assert.match(s, /d\.seller_snapshot is null/, `statement ${i + 1} fills only a document without a seller snapshot (idempotent)`);
    // the owner's decision: the company's NAME only, every other key of v1 null
    assert.match(s, /'v', 1, 'name', c\.name,/, `statement ${i + 1} writes v1 with the company's name`);
    for (const k of ['legal_name', 'name_en', 'tax_number', 'commercial_registration', 'address', 'city', 'country', 'phone', 'email']) {
      assert.match(s, new RegExp(`'${k}', null`), `statement ${i + 1} writes ${k} as null (name only)`);
    }
  });
});

test('the migration block appears once, after the triggers, with each table\'s triggers off around it', () => {
  const text = read(MIG);
  assert.equal(text.split('-- ==== BEGIN BACKFILL A1-SELLER ====').length, 2);
  const at = text.indexOf('-- ==== BEGIN BACKFILL A1-SELLER ====');
  const end = text.indexOf('-- ==== END BACKFILL A1-SELLER ====');
  for (const t of TABLES) {
    assert.ok(text.indexOf(`create trigger party_snapshot_seller before insert or update on public.${t} `) < at, `${t}: the trigger exists before the block`);
    const offLine = `alter table public.${t} ${OFF[t].map((n) => `disable trigger ${n}`).join(', ')};`;
    const onLine = `alter table public.${t} ${OFF[t].map((n) => `enable trigger ${n}`).join(', ')};`;
    const off = text.lastIndexOf(offLine, at);
    const on = text.indexOf(onLine, end);
    assert.ok(off !== -1 && off < at, `${t}: its triggers (${OFF[t].join(', ')}) are off before the block`);
    assert.ok(on > end, `${t}: and on again after it`);
  }
});

test('CI job db-upgrade runs the block again and requires six "UPDATE 0"', () => {
  const ci = read(CI);
  assert.match(ci, /BEGIN BACKFILL A1-SELLER/);
  assert.match(ci, /20270122000001_seller_snapshot\.sql/);
  assert.match(ci, /grep -c '\^UPDATE 0\$' <<<"\$a1_out"\)" = 6/);
});
