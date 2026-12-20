// T7-A7: the repository is public, so a test fixture never carries an address on a real domain.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(fileURLToPath(new URL('.', import.meta.url)), '..', '..');
const SKIP_DIRS = new Set(['node_modules', '.next', '.git', 'dist', 'out', 'coverage', 'playwright-report', 'test-results']);
const TEXT = /\.(ts|tsx|mts|mjs|js|json|sql|md|txt|csv)$/i;
const ADDRESS = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/g;

/** Reserved for examples and tests (RFC 2606 / RFC 6761); `.example` is reserved too. */
export function allowedDomain(domain) {
  const d = domain.toLowerCase();
  if (/^example\.(com|org|net)$/.test(d)) return true;
  return /(^|\.)(test|invalid|example)$/.test(d);
}

/** Addresses in `text` whose domain is not reserved. A URL's userinfo (`://user@host`), a number (`6@60.00`) and a single-letter "TLD" are not addresses. */
export function realDomainAddresses(text) {
  const out = [];
  for (const m of text.matchAll(ADDRESS)) {
    const at = m[0].lastIndexOf('@');
    const domain = m[0].slice(at + 1);
    if (/:\/\/[^\s"'`@/]*$/.test(text.slice(Math.max(0, m.index - 200), m.index))) continue;   // userinfo of a URL
    if (!/\.[A-Za-z]{2,}$/.test(domain)) continue;
    if (!allowedDomain(domain)) out.push(m[0]);
  }
  return out;
}

function* walk(dir) {
  for (const name of readdirSync(dir)) {
    if (SKIP_DIRS.has(name)) continue;
    const p = join(dir, name);
    if (statSync(p).isDirectory()) yield* walk(p);
    else if (TEXT.test(name)) yield p;
  }
}

function fixtureFiles() {
  const files = [];
  for (const base of ['src', 'scripts', 'e2e', join('supabase', 'tests')]) {
    let root;
    try { root = join(ROOT, base); statSync(root); } catch { continue; }
    for (const p of walk(root)) {
      const rel = relative(ROOT, p).split(sep).join('/');
      if (base === 'src' || base === 'scripts') { if (!rel.includes('/__tests__/')) continue; }
      files.push([rel, p]);
    }
  }
  return files;
}

test('realDomainAddresses: reserved domains pass, real ones and their letter case are caught', () => {
  assert.deepEqual(realDomainAddresses('a@example.com A@Example.COM b@example.org c@mail.test d@y.invalid e@f.example'), []);
  const real = ['Ops' + '@Gulf.AE', 'a' + '@b.sd', 'x' + '@example.com.evil.io'];   // built apart so this file carries no such address itself
  assert.deepEqual(realDomainAddresses(real.join(' ')), real);
  assert.deepEqual(realDomainAddresses('https://user@host.com/p postgresql://postgres:x@db.host.co:5432/db 6@60.00 a@b.c'), []);
});

test('no test fixture (unit tests, e2e, pgTAP) carries an address on a real domain', () => {
  const bad = [];
  for (const [rel, p] of fixtureFiles()) {
    const found = realDomainAddresses(readFileSync(p, 'utf8'));
    if (found.length) bad.push(`${rel}: ${[...new Set(found)].join(', ')}`);
  }
  assert.deepEqual(bad, [], 'use example.com, example.org, example.net, *.test or *.invalid');
});
