#!/usr/bin/env node
// Builds the self-checking apply files the owner pastes into the Supabase SQL editor, one per migration (production apply method since
// 2026-12-18; runbook docs/ops/apply-t007a-migrations.md §2). Nothing here touches a database or the network.
//
//   node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270122*.sql' --prev 20270121000007 \
//       --out /path/outside/the/repo --label T007a
//
// Each output file NN_<migration file name> is ONE `do $mzapply$` block:
//   * the migration text, byte for byte, in a dollar-quoted literal $MZTnnnn$ ... $MZTnnnn$ (nnnn = the file's position);
//   * refuses to run (raise, so nothing is applied) when the ledger already holds this version (a re-run), when md5 of the literal is not
//     the md5 of the migration file (a partial or altered paste), or when the ledger's latest version is not the expected previous one
//     (a wrong order or a skipped file);
//   * then executes the text and inserts the ledger row (supabase_migrations.schema_migrations: version, name) in the same transaction, so
//     a file applies whole or not at all.
// The previous version of file 1 is --prev; of every later file, the version of the file before it.
// The build fails when a migration's text contains one of the dollar-quote tags it would be wrapped in, or a carriage return (the editor
// may change line ends, and the md5 check would then refuse a correct paste).
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { pathToFileURL } from 'node:url';

export const OUTER_TAG = '$mzapply$';
export const innerTag = (index) => `$MZT${String(index).padStart(4, '0')}$`;
const pad2 = (n) => String(n).padStart(2, '0');
const VERSION_RE = /^(\d{14})_([A-Za-z0-9_]+)\.sql$/;

export const md5 = (text) => crypto.createHash('md5').update(text, 'utf8').digest('hex');

/** version and name from a migration file name (20270122000001_seller_snapshot.sql). */
export function parseMigrationName(fileName) {
  const m = VERSION_RE.exec(fileName);
  if (!m) throw new Error(`${fileName}: not a migration file name (<14 digits>_<name>.sql)`);
  return { version: m[1], name: m[2] };
}

/** The apply file of one migration. index and total are 1-based positions in the batch. */
export function buildApplyFile({ fileName, text, index, total, prev, label }) {
  const { version, name } = parseMigrationName(fileName);
  if (!/^\d{14}$/.test(prev)) throw new Error(`${fileName}: previous version must be 14 digits, got ${JSON.stringify(prev)}`);
  if (prev >= version) throw new Error(`${fileName}: previous version ${prev} is not before ${version}`);
  const tag = innerTag(index);
  for (const t of [tag, OUTER_TAG]) {
    if (text.includes(t)) throw new Error(`${fileName}: the migration text contains the dollar-quote tag ${t}; cannot wrap it`);
  }
  if (text.includes('\r')) throw new Error(`${fileName}: the migration text contains a carriage return; save it with LF line ends`);
  const n = pad2(index);
  const sum = md5(text);
  return [
    `-- ميزان ${label}: ملف ${n} من ${pad2(total)} — ${fileName}`,
    '-- الصق هذا الملف كاملًا في محرر SQL في Supabase واضغط Run. يُنفَّذ كله أو لا يُنفَّذ منه شيء.',
    '-- النتيجة المتوقعة: Success. No rows returned',
    `do ${OUTER_TAG}`,
    `declare t text := ${tag}${text}${tag};`,
    'begin',
    "  set local lock_timeout = '5s';",
    `  if exists (select 1 from supabase_migrations.schema_migrations where version = '${version}') then`,
    `    raise exception 'هذا الملف مطبّق من قبل (${version}). لا تُعِد تشغيله؛ انتقل إلى الملف التالي';`,
    '  end if;',
    `  if md5(t) <> '${sum}' then raise exception 'النص غير مكتمل (md5 %). أعد نسخ الملف ${n} كاملًا', md5(t); end if;`,
    `  if (select max(version) from supabase_migrations.schema_migrations) is distinct from '${prev}' then`,
    `    raise exception 'الترتيب خاطئ: المتوقع قبل هذا الملف ${prev} والموجود %', (select max(version) from supabase_migrations.schema_migrations);`,
    '  end if;',
    '  execute t;',
    `  insert into supabase_migrations.schema_migrations (version, name) values ('${version}', '${name}');`,
    'end',
    `${OUTER_TAG};`,
    '',
  ].join('\n');
}

/** Matches a glob whose only wildcards are * and ? in the last path segment (supabase/migrations/20270122*.sql). */
export function expandGlob(pattern, cwd = process.cwd()) {
  const dir = path.resolve(cwd, path.dirname(pattern));
  const base = path.basename(pattern);
  if (/[*?[]/.test(path.dirname(pattern))) throw new Error(`--glob: wildcards are allowed in the file name only: ${pattern}`);
  const re = new RegExp(`^${base.replace(/[.+^${}()|\\]/g, '\\$&').replace(/\*/g, '.*').replace(/\?/g, '.')}$`);
  return fs.readdirSync(dir).filter((f) => re.test(f)).sort().map((f) => path.join(dir, f));
}

/** Builds every file of the batch; returns [{file, out, version, prev, md5}] and writes nothing. */
export function buildBatch(files, prev, label) {
  if (files.length === 0) throw new Error('no migration file matched');
  const out = [];
  let before = prev;
  files.forEach((file, i) => {
    const fileName = path.basename(file);
    const text = fs.readFileSync(file, 'utf8');
    const { version } = parseMigrationName(fileName);
    const sql = buildApplyFile({ fileName, text, index: i + 1, total: files.length, prev: before, label });
    out.push({ file: fileName, out: `${pad2(i + 1)}_${fileName}`, version, prev: before, md5: md5(text), sql });
    before = version;
  });
  return out;
}

function main(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i += 2) {
    if (!['--glob', '--prev', '--out', '--label'].includes(argv[i]) || argv[i + 1] === undefined) {
      throw new Error('usage: build-apply-files.mjs --glob <migrations glob> --prev <version before the first file> --out <dir> [--label <batch>]');
    }
    opts[argv[i].slice(2)] = argv[i + 1];
  }
  for (const k of ['glob', 'prev', 'out']) if (!opts[k]) throw new Error(`--${k} is required`);
  const batch = buildBatch(expandGlob(opts.glob), opts.prev, opts.label ?? 'migrations');
  fs.mkdirSync(opts.out, { recursive: true });
  for (const b of batch) fs.writeFileSync(path.join(opts.out, b.out), b.sql);
  for (const b of batch) console.log(`${b.out}\tmd5 ${b.md5}\tprev ${b.prev}`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { main(process.argv.slice(2)); } catch (e) { console.error(e.message); process.exit(1); }
}
