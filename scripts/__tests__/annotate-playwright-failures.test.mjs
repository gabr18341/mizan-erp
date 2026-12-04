import { test } from 'node:test';
import assert from 'node:assert/strict';
import { annotations, failedTests } from '../annotate-playwright-failures.mjs';

const spec = (title, ok, line, msg) => ({ title, ok, file: 'a.spec.ts', line, tests: [{ results: [{ status: ok ? 'passed' : 'failed', error: msg ? { message: msg } : undefined }] }] });
const report = {
  suites: [{ title: 'a.spec.ts', file: 'a.spec.ts', specs: [spec('first', true, 3), spec('second', false, 9, '\u001b[31mError:\u001b[39m expect(x) failed\nmore')],
    suites: [{ title: 'group', specs: [spec('third', false, 20, 'Timeout')] }] }],
};

test('failedTests: every failed spec with file, line, nested title and the first error line (no colours)', () => {
  const f = failedTests(report);
  assert.deepEqual(f.map((x) => [x.file, x.line, x.title, x.error]), [
    ['e2e/a.spec.ts', 9, 'second', 'Error: expect(x) failed'],
    ['e2e/a.spec.ts', 20, 'group › third', 'Timeout'],
  ]);
});

test('annotations: all failures named, packed under 4 KB each, at most 10 annotations, the rest counted', () => {
  const few = Array.from({ length: 30 }, (_, i) => ({ file: 'f.ts', line: i, title: `t${i}`, error: 'boom' }));
  const a = annotations(few);
  assert.equal(a.length, 1);
  assert.match(a[0], /^::error title=e2e failed tests 1-30 of 30::f\.ts:0 t0 — boom%0A/);
  const long = Array.from({ length: 300 }, (_, i) => ({ file: 'f.ts', line: i, title: `t${i} ${'x'.repeat(100)}`, error: '' }));
  const b = annotations(long);
  assert.ok(b.length >= 2 && b.length <= 11);
  assert.ok(b.every((l) => l.length < 4096));
  const huge = Array.from({ length: 3000 }, (_, i) => ({ file: 'f.ts', line: i, title: `t${i} ${'x'.repeat(100)}`, error: '' }));
  const c = annotations(huge);
  assert.equal(c.length, 11);
  assert.match(c[10], /\d+ more failed tests are not listed/);
});

test('annotations: nothing failed, nothing emitted', () => {
  assert.deepEqual(annotations([]), []);
});
