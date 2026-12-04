import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkPgtap } from '../check-pgtap-output.mjs';

const good = `# Subtest: tests.test_a()
    ok 1 - one
    1..1
ok 1 - tests.test_a
# Subtest: tests.test_b()
    ok 1 - two
    1..1
ok 2 - tests.test_b
1..2
`;

test('passes when the plan matches the top-level results', () => {
  const r = checkPgtap(good);
  assert.equal(r.ok, true);
  assert.deepEqual([r.plan, r.passed, r.failed], [2, 2, 0]);
});

test('fails on a failing assertion, even nested', () => {
  const r = checkPgtap(good.replace('    ok 1 - one', '    not ok 1 - one'));
  assert.equal(r.ok, false);
  assert.match(r.problems[0], /failing/);
});

test('fails when a test is missing from the results (plan > counted)', () => {
  const r = checkPgtap(good.replace('ok 2 - tests.test_b\n', ''));
  assert.equal(r.ok, false);
  assert.match(r.problems.join(), /plan says 2 tests but 1/);
});

test('fails with no plan, a duplicated plan, or an empty plan', () => {
  assert.equal(checkPgtap(good.replace('1..2\n', '')).ok, false);
  assert.equal(checkPgtap(good + '1..2\n').ok, false);
  const r = checkPgtap('1..0\n');
  assert.equal(r.ok, false);
  assert.match(r.problems.join(), /no tests ran/);
});

test('a truncated run (more results than planned) fails too', () => {
  assert.equal(checkPgtap(good.replace('1..2', '1..1')).ok, false);
});

import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pgtapAnnotations } from '../check-pgtap-output.mjs';

const failing = `# Subtest: tests.test_a()
    ok 1 - one
    not ok 2 - two
    # Failed test 2: "two"
    #         have: 1
    #         want: 2
    1..2
not ok 1 - tests.test_a
# Subtest: tests.test_b()
    not ok 1 - three
    # Failed test 1: "three"
    1..1
not ok 2 - tests.test_b
1..2
`;

test('annotations: one per failing line with the subtest and its diagnostics', () => {
  const a = pgtapAnnotations(failing, 'bundle-001');
  assert.equal(a.length, 4);
  assert.match(a[0], /^::error title=pgTAP bundle-001::\[tests\.test_a\(\)\]%0A\s*not ok 2 - two%0A\s*# Failed test 2: "two"%0A.*have: 1%0A.*want: 2$/);
  assert.match(a[1], /not ok 1 - tests\.test_a/);
  assert.match(a[2], /\[tests\.test_b\(\)\]%0Anot ok 1 - three%0A\s*# Failed test 1/);
});

test('annotations: at most 10, then one summary with the count; a plan problem has its own line', () => {
  const many = Array.from({ length: 13 }, (_, i) => `not ok ${i + 1} - t${i}`).join('\n') + '\n1..13\n';
  const a = pgtapAnnotations(many, 'b');
  assert.equal(a.length, 11);
  assert.match(a[10], /13 failing lines in this bundle, the first 10 are annotated/);
  const cut = pgtapAnnotations('ok 1 - a\n1..3\n', 'b');
  assert.equal(cut.length, 1);
  assert.match(cut[0], /plan says 3 tests but 1 ok\/not ok/);
});

test('annotations: long diagnostics are cut to 1 KB and workflow characters are escaped', () => {
  const a = pgtapAnnotations(`not ok 1 - 100% done, really: yes\n# ${'x'.repeat(3000)}\n1..1\n`, 'b:c,d');
  assert.match(a[0], /^::error title=pgTAP b%3Ac%2Cd::/);
  assert.match(a[0], /100%25 done/);
  assert.ok(a[0].length < 1300);
});

function run(env) {
  const f = join(mkdtempSync(join(tmpdir(), 'pgtap-')), 'bundle-007.sql.out');
  writeFileSync(f, failing);
  return spawnSync('node', ['scripts/check-pgtap-output.mjs', f], { encoding: 'utf8', env: { PATH: process.env.PATH, ...env } });
}

test('the script: with GITHUB_ACTIONS it emits the annotations, without it prints what it printed before; exit code 1 either way', () => {
  const on = run({ GITHUB_ACTIONS: 'true' });
  const off = run({});
  assert.equal(on.status, 1);
  assert.equal(off.status, 1);
  assert.match(on.stderr, /::error::pgTAP: 4 failing line\(s\)/);
  assert.match(on.stderr, /::error title=pgTAP bundle-007::/);
  assert.doesNotMatch(off.stderr, /title=pgTAP/);
  assert.match(off.stderr, /::error::pgTAP: 4 failing line\(s\)/);
});
