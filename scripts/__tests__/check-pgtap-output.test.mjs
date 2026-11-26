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
