import { test } from 'node:test';
import assert from 'node:assert/strict';
import { annotations, failedTests, mainExcerpt, pageUrl } from '../annotate-playwright-failures.mjs';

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

const ctxMd = `# Page snapshot

\`\`\`yaml
- banner:
  - link "ميزان":
    - /url: /c1
- main:
  - heading "إذن إضافة" [level=1]
  - combobox "المخزن":
    - option "كل المخازن" [selected]
  - paragraph: ${'طويل '.repeat(200)}
- contentinfo:
  - text: footer
\`\`\`
`;

test('mainExcerpt: the main region only, one line, ~600 characters, without link targets and options', () => {
  const x = mainExcerpt(ctxMd);
  assert.match(x, /^heading "إذن إضافة" \[level=1\] \| combobox "المخزن": \| paragraph:/);
  assert.ok(x.length <= 600);
  assert.doesNotMatch(x, /footer|\/url|option/);
  assert.equal(mainExcerpt('no snapshot here'), '');
  assert.equal(mainExcerpt('x\n```yaml\n- heading "404" [level=1]\n- alert\n```\ny'), 'heading "404" [level=1] | alert');
});

test('pageUrl: from the failure text', () => {
  assert.equal(pageUrl('Expected pattern: /x/\nReceived string: "http://localhost:3100/c/inventory/receipt-vouchers?tab=drafts"'), 'http://localhost:3100/c/inventory/receipt-vouchers?tab=drafts');
  assert.equal(pageUrl('nothing'), '');
});

test('failedTests + annotations carry the page excerpt and URL when error-context.md is named, within the 4 KB cap', () => {
  const rep = { suites: [{ title: 'a.spec.ts', file: 'a.spec.ts', specs: [{ title: 'x', ok: false, file: 'a.spec.ts', line: 5, tests: [{ results: [{ status: 'failed',
    error: { message: 'Error: not found\nReceived string: "http://h/p"' }, attachments: [{ name: 'error-context', path: '/tmp/e/error-context.md' }] }] }] }] }] };
  const f = failedTests(rep, (p) => (p === '/tmp/e/error-context.md' ? ctxMd : ''));
  assert.equal(f[0].url, 'http://h/p');
  assert.match(f[0].page, /^heading/);
  const a = annotations(f);
  assert.match(a[0], /@ http:\/\/h\/p/);
  assert.match(a[0], /\[main: heading/);
  assert.ok(a.every((l) => l.length < 4096));
  assert.equal(failedTests(rep, () => '')[0].page, '');
});
