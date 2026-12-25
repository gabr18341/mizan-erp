// The migrations 20270126000001..07 (T012) copy functions that post money and stock. What they add stands between /*T12>*/ and /*<T12*/; a text they
// replace is kept in its mark, /*T12 was "<old>"*/new/*<T12*/. With the marks undone, each function must be, byte for byte, the text of the last
// migration before the release that defines it, and that migration must be the one its heading names (as t10-bodies.test.mjs does for T010).
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const all = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
const FILES = all.filter((f) => /^20270126\d{6}_/.test(f));
const before = all.filter((f) => f < FILES[0]).reverse();

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
const undo = (s) => s.replace(/\/\*T12 was "([^"]*)"\*\/[\s\S]*?\/\*<T12\*\//g, "$1")
  .replace(/^\/\*T12>\*\/[\s\S]*?\/\*<T12\*\/\n/gm, "").replace(/\/\*T12>\*\/[\s\S]*?\/\*<T12\*\//g, "");

test("the backfill of 1143 is one text wherever it runs", () => {
  const blocks = (s) => s.match(/^-- ==== BEGIN BACKFILL T12-1143 ====\n[\s\S]*?^-- ==== END BACKFILL T12-1143 ====$/gm) ?? [];
  const every = [...FILES.flatMap((f) => blocks(read(f))), ...blocks(fs.readFileSync(path.join(dir, "..", "tests", "t12_delivery", "account.test.sql"), "utf8"))];
  assert.ok(every.length >= 2);
  assert.equal(new Set(every).size, 1);
});
const seen = new Set();
for (const file of FILES) {
  const text = read(file);
  for (const [, name] of text.matchAll(/^create or replace function ([a-z_]+\.\w+)\(/gm)) {
    const source = before.find((f) => definition(read(f), name) !== null);
    if (!source) continue; // new in this release
    test(`${file}: ${name} is the body of ${source} with only the marked parts added`, () => {
      assert.ok(!seen.has(name), "copied twice in one release");
      seen.add(name);
      const now = definition(text, name);
      assert.ok(now.includes("/*<T12*/"), "adds nothing");
      assert.equal(undo(now), definition(read(source), name));
      assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
    });
  }
}
