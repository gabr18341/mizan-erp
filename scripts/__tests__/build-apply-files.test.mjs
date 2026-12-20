// The generator of the self-checking apply files (scripts/ops/build-apply-files.mjs; runbook docs/ops/apply-t007a-migrations.md).
// No database: the end-to-end run of the generated files on a database is recorded in the release report.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { buildApplyFile, buildBatch, expandGlob, innerTag, md5, parseMigrationName } from '../ops/build-apply-files.mjs';

const TEXT = "-- a migration\nset local lock_timeout = '5s';\ncreate function x() returns int language sql as $$ select 1 $$;\n";
const one = (over = {}) => buildApplyFile({ fileName: '20270122000001_seller_snapshot.sql', text: TEXT, index: 1, total: 3, prev: '20270121000007', label: 'T007a', ...over });

test('parses version and name from the file name', () => {
  assert.deepEqual(parseMigrationName('20270122000003_acc_tax_kind_correct.sql'), { version: '20270122000003', name: 'acc_tax_kind_correct' });
  assert.throws(() => parseMigrationName('seller_snapshot.sql'), /not a migration file name/);
});

test('wraps the text byte for byte with its md5, the guards, execute and the ledger row, in one do block', () => {
  const sql = one();
  assert.match(sql, /^-- ميزان T007a: ملف 01 من 03 — 20270122000001_seller_snapshot\.sql\n/);
  assert.ok(sql.includes(`declare t text := $MZT0001$${TEXT}$MZT0001$;`));
  assert.ok(sql.includes(`if md5(t) <> '${md5(TEXT)}' then raise exception 'النص غير مكتمل (md5 %). أعد نسخ الملف 01 كاملًا', md5(t); end if;`));
  assert.ok(sql.includes("where version = '20270122000001') then"));
  assert.ok(sql.includes("is distinct from '20270121000007' then"));
  assert.ok(sql.includes("insert into supabase_migrations.schema_migrations (version, name) values ('20270122000001', 'seller_snapshot');"));
  // order: re-run guard, md5, previous version, execute, ledger
  const at = (s) => sql.indexOf(s);
  assert.ok(at('where version =') < at('if md5(t)') && at('if md5(t)') < at('is distinct from') && at('is distinct from') < at('execute t;')
    && at('execute t;') < at('insert into supabase_migrations'));
  assert.equal(sql.split('$mzapply$').length - 1, 2);
  assert.ok(sql.endsWith('end\n$mzapply$;\n'));
});

test('the literal tag follows the file position', () => {
  assert.equal(innerTag(12), '$MZT0012$');
  assert.ok(one({ index: 2 }).includes('$MZT0002$'));
});

test('refuses a text that holds the dollar-quote tag it would use, or the outer tag', () => {
  assert.throws(() => one({ text: 'select $MZT0001$x$MZT0001$;\n' }), /contains the dollar-quote tag \$MZT0001\$/);
  assert.doesNotThrow(() => one({ text: 'select $MZT0002$x$MZT0002$;\n' }));
  assert.throws(() => one({ text: 'do $mzapply$ begin end $mzapply$;\n' }), /contains the dollar-quote tag \$mzapply\$/);
});

test('refuses a carriage return and a previous version that is not before the file', () => {
  assert.throws(() => one({ text: 'select 1;\r\n' }), /carriage return/);
  assert.throws(() => one({ prev: '20270122000001' }), /is not before/);
  assert.throws(() => one({ prev: '2027' }), /14 digits/);
});

test('a batch chains the previous versions and names the files NN_<file>', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mz-apply-'));
  try {
    fs.writeFileSync(path.join(dir, '20270122000002_b.sql'), 'select 2;\n');
    fs.writeFileSync(path.join(dir, '20270122000001_a.sql'), 'select 1;\n');
    fs.writeFileSync(path.join(dir, '20270121000007_old.sql'), 'select 0;\n');
    const files = expandGlob(path.join(dir, '20270122*.sql'));
    assert.deepEqual(files.map((f) => path.basename(f)), ['20270122000001_a.sql', '20270122000002_b.sql']);
    const b = buildBatch(files, '20270121000007', 'T');
    assert.deepEqual(b.map((x) => [x.out, x.prev, x.md5]), [
      ['01_20270122000001_a.sql', '20270121000007', md5('select 1;\n')],
      ['02_20270122000002_b.sql', '20270122000001', md5('select 2;\n')],
    ]);
    assert.ok(b[1].sql.includes('ملف 02 من 02'));
    assert.throws(() => buildBatch(expandGlob(path.join(dir, '2099*.sql')), '20270121000007', 'T'), /no migration file matched/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
