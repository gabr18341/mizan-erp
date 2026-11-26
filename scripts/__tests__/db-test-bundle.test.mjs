import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { buildBundle } from '../db-test-bundle.mjs';

function fixture(files) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'bundle-'));
  for (const [rel, content] of Object.entries(files)) {
    const p = path.join(root, rel);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.writeFileSync(p, content);
  }
  return root;
}

test('orders parts', () => {
  const root = fixture({
    'supabase/migrations/20261201000002_b.sql': 'select 2;\n',
    'supabase/migrations/20261201000001_a.sql': 'select 1;\n',
    'supabase/tests/_helpers.sql': 'select 3;\n',
    'supabase/tests/platform/x.test.sql': 'select 4;\n',
    'supabase/tests/000_invariants.test.sql': 'select 5;\n',
  });
  const b = buildBundle({ root, pattern: '^test_' });
  const idx = (s) => b.indexOf(s);
  const order = [
    '_a.sql', '_b.sql', 'create schema if not exists tests;',
    '_helpers.sql', '000_invariants', 'platform/x',
  ].map(idx);
  assert.ok(order.every((i) => i >= 0));
  assert.deepEqual(order, [...order].sort((p, q) => p - q));
  assert.ok(b.startsWith('begin;'));
  assert.ok(b.endsWith('rollback;\n'));
});

test('skips applied migrations', () => {
  const root = fixture({
    'supabase/migrations/20261201000001_a.sql': 'select 1;\n',
    'supabase/migrations/20261201000002_b.sql': 'select 2;\n',
    'supabase/.applied': '20261201000001_a.sql\n\n# comment\n',
  });
  const b = buildBundle({ root, pattern: '^test_' });
  assert.ok(b.includes('-- ==== supabase/migrations/20261201000002_b.sql ===='));
  assert.ok(!b.includes('-- ==== supabase/migrations/20261201000001_a.sql ===='));
});

test('unknown applied name throws', () => {
  const root = fixture({
    'supabase/migrations/20261201000001_a.sql': 'select 1;\n',
    'supabase/.applied': 'renamed.sql\n',
  });
  assert.throws(() => buildBundle({ root, pattern: '^test_' }), /not found.*renamed\.sql|renamed\.sql.*not found/i);
});

test('escapes pattern', () => {
  const root = fixture({ 'supabase/migrations/.gitkeep': '' });
  const b = buildBundle({ root, pattern: "^test_o'k" });
  assert.ok(b.includes(`runtests('tests'::name, '^test_o''k')`));
});

test('rejects transaction control in files', () => {
  const root = fixture({ 'supabase/tests/bad.test.sql': 'select 1;\n  ROLLBACK;  \n' });
  assert.throws(() => buildBundle({ root, pattern: '^test_' }), /bad\.test\.sql/);
});

test('enforces size limit', () => {
  const root = fixture({
    'supabase/migrations/20261201000001_big.sql': '-- ' + 'x'.repeat(1_950_000) + '\n',
  });
  assert.throws(() => buildBundle({ root, pattern: '^test_' }), /bytes/);
});

test('appends missing trailing newline', () => {
  const root = fixture({
    'supabase/migrations/20261201000001_a.sql': 'select 1;',
    'supabase/migrations/20261201000002_b.sql': 'select 2;\n',
  });
  const b = buildBundle({ root, pattern: '^test_' });
  assert.ok(b.includes('select 1;\n-- ==== supabase/migrations/20261201000002_b.sql'));
});

test('exclude skips matching test files only (never migrations or helpers)', () => {
  const root = fixture({
    'supabase/migrations/20261201000001_audit.test.sql.sql': 'select 1;\n',
    'supabase/tests/_helpers.sql': 'select 3;\n',
    'supabase/tests/platform/audit.test.sql': 'select 4;\n',
    'supabase/tests/platform/other.test.sql': 'select 5;\n',
  });
  const b = buildBundle({ root, pattern: '^test_', exclude: ['audit.test.sql', '_helpers'] });
  assert.ok(!b.includes('platform/audit.test.sql'));
  assert.ok(b.includes('platform/other.test.sql'));
  assert.ok(b.includes('20261201000001_audit.test.sql.sql'));
  assert.ok(b.includes('_helpers.sql'));
});
