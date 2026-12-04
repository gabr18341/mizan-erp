import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { buildBundle, buildSplit } from '../db-test-bundle.mjs';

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
  const root = fixture({
    'supabase/migrations/.gitkeep': '',
    'supabase/tests/a.test.sql': "create or replace function tests.test_o() returns setof text language sql as $$ select 1 $$;\n",
  });
  const b = buildBundle({ root, pattern: "^test_o|'k" });
  assert.ok(b.includes(`runtests('tests'::name, '^test_o|''k')`));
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

test('assumeApplied: no migration is pending, even one missing from .applied; .applied is ignored', () => {
  const root = fixture({
    'supabase/migrations/20261201000001_a.sql': 'select 1;\n',
    'supabase/migrations/20261201000002_b.sql': 'select 2;\n',
    'supabase/.applied': 'renamed-or-unknown.sql\n',
  });
  const b = buildBundle({ root, pattern: '^test_', assumeApplied: true });
  assert.ok(!b.includes('-- ==== supabase/migrations/'));
  assert.ok(b.includes('create extension if not exists pgtap'));
  assert.ok(b.endsWith('rollback;\n'));
});

test('--assume-applied flag on the CLI (no value) leaves other options working', async () => {
  const { execFileSync } = await import('node:child_process');
  const root = fixture({
    'supabase/migrations/20261201000001_a.sql': 'select 1;\n',
    'supabase/tests/a.test.sql': 'create or replace function tests.test_x() returns setof text language sql as $$ select 1 $$;\n',
  });
  const out = path.join(root, 'out.sql');
  const script = path.join(path.dirname(new URL(import.meta.url).pathname), '..', 'db-test-bundle.mjs');
  const msg = execFileSync('node', [script, '--root', root, '--assume-applied', '--out', out, '--pattern', '^test_x'], { encoding: 'utf8' });
  assert.match(msg, /0 pending migrations/);
  assert.ok(fs.readFileSync(out, 'utf8').includes("'^test_x'"));
});

test('a --pattern that matches no test function is refused (it would print 1..0)', () => {
  const root = fixture({
    'supabase/tests/a.test.sql': 'create or replace function tests.test_ctl_01_x() returns setof text language sql as $$ select 1 $$;\n',
  });
  assert.throws(() => buildBundle({ root, pattern: 'control_accounts' }), /matches no test function/);
  assert.doesNotThrow(() => buildBundle({ root, pattern: 'test_ctl' }));
});

test('split mode: one bundle per test directory, with the helper-defining files it needs and only its own tests', () => {
  const T = (n) => `create or replace function tests.test_${n}() returns setof text language sql as $$ select 1 $$;\n`;
  const root = fixture({
    'supabase/migrations/.gitkeep': '',
    'supabase/tests/_helpers.sql': 'select 0;\n',
    'supabase/tests/accounting/h.test.sql': 'create or replace function tests.acc_helper() returns int language sql as $$ select 1 $$;\n' + T('acc_1'),
    'supabase/tests/accounting/other.test.sql': T('acc_2'),
    'supabase/tests/sales/s.test.sql': 'select tests.acc_helper();\n' + T('sal_1'),
    'supabase/tests/platform/p.test.sql': T('plat_1'),
    'supabase/tests/000_inv.test.sql': T('inv_1'),
  });
  const r = buildSplit({ root, assumeApplied: true });
  assert.deepEqual(r.map((b) => b.name).sort(), ['accounting', 'platform', 'root', 'sales']);
  const by = Object.fromEntries(r.map((b) => [b.name, b.sql]));
  assert.ok(by.sales.includes('accounting/h.test.sql'), 'sales brings the file defining acc_helper');
  assert.ok(!by.sales.includes('accounting/other.test.sql'), '... but not unrelated files');
  assert.ok(by.sales.includes("'^(test_sal_1)$'"), '... and runs only its own tests');
  assert.ok(by.accounting.includes("'^(test_acc_1|test_acc_2)$'"));
  assert.ok(!by.platform.includes('accounting/'));
  // every test function is run by exactly one bundle
  const ran = r.flatMap((b) => b.tests);
  assert.equal(ran.reduce((a, b) => a + b, 0), 5);
  for (const b of r) { assert.ok(b.sql.startsWith('begin;')); assert.ok(b.sql.endsWith('rollback;\n')); }
});

test('split mode keeps the size limit per bundle', () => {
  const root = fixture({
    'supabase/migrations/.gitkeep': '',
    'supabase/tests/a/x.test.sql': 'create or replace function tests.test_x() returns setof text language sql as $$ select 1 $$;\n-- ' + 'x'.repeat(1_950_000) + '\n',
  });
  assert.throws(() => buildSplit({ root, assumeApplied: true }), /bytes/);
});

test('split mode: the suite-wide setup/teardown fixtures are in every bundle, and no test runs twice', () => {
  const T = (n) => `create or replace function tests.test_${n}() returns setof text language sql as $$ select 1 $$;\n`;
  const root = fixture({
    'supabase/migrations/.gitkeep': '',
    'supabase/tests/zzz_inv.test.sql': 'create or replace function tests.teardown_ledger() returns setof text language sql as $$ select 1 $$;\n' + T('zz_1'),
    'supabase/tests/a/x.test.sql': 'create or replace function tests.teardown_stock() returns setof text language sql as $$ select 1 $$;\n' + T('a_1'),
    'supabase/tests/b/y.test.sql': T('b_1'),
  });
  const r = buildSplit({ root, assumeApplied: true });
  for (const b of r) {
    assert.ok(b.sql.includes('zzz_inv.test.sql') && b.sql.includes('a/x.test.sql'), `${b.name} has both fixtures`);
  }
  const by = Object.fromEntries(r.map((b) => [b.name, b.sql]));
  assert.ok(by.b.includes("'^(test_b_1)$'"), 'the fixture files own tests are not run in the b bundle');
  const runs = r.map((b) => /runtests\('tests'::name, '([^']*)'\)/.exec(b.sql)[1]);
  assert.deepEqual(runs.sort(), ['^(test_a_1)$', '^(test_b_1)$', '^(test_zz_1)$']);
});

test('split mode refuses a test function declared in a form the discovery would miss', () => {
  const root = fixture({
    'supabase/migrations/.gitkeep': '',
    'supabase/tests/a/x.test.sql': 'create or replace function tests.test_ok() returns setof text language sql as $$ select 1 $$;\n'
      + 'create or replace function "tests"."test_quoted"() returns setof text language sql as $$ select 1 $$;\n',
  });
  assert.throws(() => buildSplit({ root, assumeApplied: true }), /test_quoted/);
});
