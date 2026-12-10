#!/usr/bin/env node
// Lists EVERY failed Playwright test as workflow annotations (CI job `e2e`, step "Annotate failed tests"). The `github` reporter annotates at
// most 10 failures with their error; this reads the JSON reporter's file and names all of them as "file:line title", packed into annotations
// of under 4 KB. Node built-ins only. Usage: node scripts/annotate-playwright-failures.mjs [results.json]
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

const escapeData = (v) => String(v).replace(/%/g, '%25').replace(/\r/g, '%0D').replace(/\n/g, '%0A');
const escapeProp = (v) => escapeData(v).replace(/:/g, '%3A').replace(/,/g, '%2C');
const plain = (s) => String(s ?? '').replace(/\u001b\[[0-9;]*m/g, '');

/** The page URL the failure text names (a toHaveURL «Received string» or a call-log «navigated to»), else "". */
export function pageUrl(message) {
  const m = /(?:Received string:|Received:|navigated to)\s*"?(https?:\/\/[^\s"]+)/.exec(plain(message));
  return m ? m[1] : '';
}

/** The first ~600 characters of the main region (else the whole snapshot) of Playwright's error-context.md (its ARIA snapshot), one line, lines joined by « | ». */
export function mainExcerpt(markdown, size = 600) {
  const lines = String(markdown ?? '').split('\n');
  const at = lines.findIndex((l) => /^\s*- main\b/.test(l));
  if (at < 0) {
    // a page without a main region (an error page, a dialog-only page): the snapshot's own first lines
    const from = lines.findIndex((l) => /^```yaml/.test(l));
    if (from < 0) return '';
    const rest = lines.slice(from + 1);
    const end = rest.findIndex((l) => /^```/.test(l));
    return (end < 0 ? rest : rest.slice(0, end)).map((l) => l.trim().replace(/^- /, '')).filter((l) => l && !/^\/url:|^option\b/.test(l)).join(' | ').slice(0, size);
  }
  const indent = lines[at].length - lines[at].trimStart().length;
  const body = [];
  for (let i = at + 1; i < lines.length; i += 1) {
    const l = lines[i];
    if (l.trim() === '') continue;
    if (l.length - l.trimStart().length <= indent) break;
    if (/^\s*- \/url:/.test(l) || /^\s*- option\b/.test(l)) continue;
    body.push(l.trim().replace(/^- /, ''));
  }
  return body.join(' | ').slice(0, size);
}

/** Every failed spec of a Playwright JSON report: { file, line, title, error, url, page } (error = its first line, cut to 160 characters;
 *  page = the main region of its error-context.md when the report names that file and it can be read). */
export function failedTests(report, read = (f) => { try { return fs.readFileSync(f, 'utf8'); } catch { return ''; } }) {
  const out = [];
  const walk = (suite, titles) => {
    const here = suite.title && !/\.(spec|test)\.[tj]sx?$/.test(suite.title) ? [...titles, suite.title] : titles;
    for (const spec of suite.specs ?? []) {
      if (spec.ok !== false) continue;
      const results = (spec.tests ?? []).flatMap((t) => t.results ?? []);
      const bad = results.find((r) => r.status === 'failed' || r.status === 'timedOut' || r.status === 'interrupted');
      const first = plain(bad?.error?.message ?? '').split('\n').map((l) => l.trim()).find(Boolean) ?? '';
      const ctx = (bad?.attachments ?? []).find((a) => a.name === 'error-context' || /error-context\.md$/.test(a.path ?? ''));
      out.push({
        file: `e2e/${spec.file ?? suite.file ?? ''}`, line: spec.line ?? 0, title: [...here, spec.title].join(' › '), error: first.slice(0, 160),
        url: pageUrl(bad?.error?.message), page: ctx?.path ? mainExcerpt(read(ctx.path)) : '',
      });
    }
    for (const s of suite.suites ?? []) walk(s, here);
  };
  for (const s of report.suites ?? []) walk(s, []);
  return out;
}

/** The annotations: failures are packed into annotations of at most 3800 characters, at most 10 annotations, then one naming how many were left out. */
export function annotations(failed, { limit = 3800, max = 10 } = {}) {
  const lines = failed.map((f) => `${f.file}:${f.line} ${f.title}${f.error ? ` — ${f.error}` : ''}${f.url ? ` @ ${f.url}` : ''}${f.page ? ` [main: ${f.page}]` : ''}`.slice(0, 1000));
  const chunks = [];
  let cur = [], size = 0, from = 0;
  lines.forEach((l, i) => {
    if (cur.length && size + l.length + 1 > limit) { chunks.push({ from, lines: cur }); cur = []; size = 0; from = i; }
    cur.push(l); size += l.length + 1;
  });
  if (cur.length) chunks.push({ from, lines: cur });
  const out = chunks.slice(0, max).map((c) => {
    const title = `e2e failed tests ${c.from + 1}-${c.from + c.lines.length} of ${failed.length}`;
    return `::error title=${escapeProp(title)}::${escapeData(c.lines.join('\n'))}`;
  });
  const shown = chunks.slice(0, max).reduce((n, c) => n + c.lines.length, 0);
  if (failed.length > shown) out.push(`::error title=${escapeProp('e2e failed tests')}::${escapeData(`${failed.length - shown} more failed tests are not listed`)}`);
  return out;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const file = process.argv[2] ?? 'test-results/results.json';
  if (!fs.existsSync(file)) { console.log(`no ${file}: nothing to annotate`); process.exit(0); }
  const failed = failedTests(JSON.parse(fs.readFileSync(file, 'utf8')));
  for (const a of annotations(failed)) console.log(a);
  console.log(`${failed.length} failed test(s) listed`);
}
