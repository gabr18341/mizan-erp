#!/usr/bin/env node
// Builds one SQL bundle (begin; pgtap; pending migrations; tests; runtests; rollback;)
// to be run through Supabase MCP execute_sql. Node built-ins only.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const MAX_BYTES = 1_900_000;
const TX_LINE = /^(commit|rollback|begin);$/i;

function walk(dir) {
  const out = [];
  if (!fs.existsSync(dir)) return out;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...walk(p));
    else out.push(p);
  }
  return out;
}

const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

function readApplied(root) {
  const f = path.join(root, 'supabase', '.applied');
  if (!fs.existsSync(f)) return [];
  return fs.readFileSync(f, 'utf8').split('\n').map((l) => l.trim())
    .filter((l) => l && !l.startsWith('#'));
}

function listMigrations(root) {
  const dir = path.join(root, 'supabase', 'migrations');
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir).filter((n) => n.endsWith('.sql')).sort(cmp);
}

function part(root, abs) {
  const rel = path.relative(root, abs).split(path.sep).join('/');
  let text = fs.readFileSync(abs, 'utf8');
  for (const line of text.split('\n')) {
    if (TX_LINE.test(line.trim())) {
      throw new Error(`${rel}: contains transaction control (${line.trim()}), which would end the bundle transaction`);
    }
  }
  if (!text.endsWith('\n')) text += '\n';
  return `-- ==== ${rel} ====\n${text}`;
}

export function buildBundle({ root, pattern = '^test_', exclude = [], assumeApplied = false }) {
  return buildWithStats({ root, pattern, exclude, assumeApplied }).sql;
}

// assumeApplied (CI): `supabase db reset` already applied every migration to the local database, so none is pending
// and supabase/.applied (the dev project's ledger) is ignored. Applying them again inside the bundle would fail.
function buildWithStats({ root, pattern = '^test_', exclude = [], assumeApplied = false }) {
  const all = listMigrations(root);
  const applied = assumeApplied ? all : readApplied(root);
  for (const name of applied) {
    if (!all.includes(name)) throw new Error(`applied migration not found in supabase/migrations/: ${name}`);
  }
  const pending = all.filter((n) => !applied.includes(n));
  const testsDir = path.join(root, 'supabase', 'tests');
  const helpers = path.join(testsDir, '_helpers.sql');
  const relOf = (p) => path.relative(root, p).split(path.sep).join('/');
  const allTests = walk(testsDir).filter((p) => p.endsWith('.test.sql'));
  const excluded = allTests.filter((p) => exclude.some((x) => relOf(p).includes(x))).map(relOf);
  const testFiles = allTests
    .filter((p) => !exclude.some((x) => relOf(p).includes(x)))
    .sort((a, b) => cmp(path.relative(testsDir, a).split(path.sep).join('/'), path.relative(testsDir, b).split(path.sep).join('/')));

  // a pattern that matches no test function would print `1..0` and look green: refuse it here (names are read from the test
  // files; runtests() applies the pattern to the function names)
  const names = testFiles.flatMap((p) => [...fs.readFileSync(p, 'utf8').matchAll(/create\s+(?:or\s+replace\s+)?function\s+tests\.([a-z0-9_]+)/gi)].map((m) => m[1]));
  let rx;
  try { rx = new RegExp(pattern); } catch { rx = null; }
  if (pattern !== '^test_' && rx && !names.some((n) => rx.test(n))) throw new Error(`--pattern ${pattern} matches no test function (runtests would print 1..0)`);

  const parts = [
    'begin;\n',
    'create extension if not exists pgtap with schema extensions;\n',
    'set local search_path = public, extensions;\n',
    ...pending.map((n) => part(root, path.join(root, 'supabase', 'migrations', n))),
    'create schema if not exists tests;\n',
    ...(fs.existsSync(helpers) ? [part(root, helpers)] : []),
    ...testFiles.map((p) => part(root, p)),
    `select * from runtests('tests'::name, '${pattern.replace(/'/g, "''")}');\n`,
    'rollback;\n',
  ];
  const sql = parts.join('');
  const bytes = Buffer.byteLength(sql);
  if (bytes > MAX_BYTES) throw new Error(`bundle is ${bytes} bytes, over the ${MAX_BYTES} byte limit`);
  return { sql, bytes, pending: pending.length, tests: testFiles.length, excluded };
}

function main(argv) {
  const opts = {};
  const exclude = [];
  let assumeApplied = false;
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i];
    if (k === '--assume-applied') { assumeApplied = true; i -= 1; continue; }
    if (!['--pattern', '--out', '--root', '--exclude'].includes(k) || argv[i + 1] === undefined) {
      throw new Error(`usage: db-test-bundle.mjs [--pattern <regex>] [--out <path>] [--root <dir>] [--exclude <substring>]... [--assume-applied]`);
    }
    if (k === '--exclude') exclude.push(argv[i + 1]);
    else opts[k.slice(2)] = argv[i + 1];
  }
  const root = path.resolve(opts.root ?? path.join(path.dirname(fileURLToPath(import.meta.url)), '..'));
  const out = path.resolve(opts.out ?? path.join(root, 'supabase', '.test-build', 'bundle.sql'));
  const r = buildWithStats({ root, pattern: opts.pattern ?? '^test_', exclude, assumeApplied });
  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(out, r.sql);
  console.log(`${out} (${r.pending} pending migrations, ${r.tests} test files, ${r.bytes} bytes)`
    + (r.excluded.length ? ` excluded: ${r.excluded.join(', ')}` : ''));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { main(process.argv.slice(2)); } catch (e) { console.error(e.message); process.exit(1); }
}
