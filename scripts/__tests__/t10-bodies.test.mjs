// The migrations 20270124000001..09 (T010) copy functions whose bodies hold rules of security. What they add stands between /*T10>*/ and
// /*<T10*/; a text they replace is kept in its mark, /*T10 was "<old>"*/new/*<T10*/. With the marks undone, each function must be, byte for byte, the
// text of the last migration before the release that defines it, and that migration must be the one its heading names.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const all = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
const FILES = all.filter((f) => /^20270124\d{6}_/.test(f));
const before = all.filter((f) => f < FILES[0]).reverse();

/** The last definition of a function in a text, to the end of its dollar-quoted body; «create function» is read as «create or replace function». */
function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
/** A mark that opens a line goes with its line end; one inside a line leaves the rest of the line. */
const undo = (s) => s.replace(/\/\*T10 was "([^"]*)"\*\/[\s\S]*?\/\*<T10\*\//g, "$1")
  .replace(/^\/\*T10>\*\/[\s\S]*?\/\*<T10\*\/\n/gm, "").replace(/\/\*T10>\*\/[\s\S]*?\/\*<T10\*\//g, "");

test("the backfill of the links is one text in both files and in the database tests that run it", () => {
  const blocks = (s) => s.match(/^-- ==== BEGIN BACKFILL T10-TOKENS ====\n[\s\S]*?^-- ==== END BACKFILL T10-TOKENS ====$/gm) ?? [];
  const every = [FILES[0], FILES[8]].flatMap((f) => blocks(read(f)));
  const tested = blocks(fs.readFileSync(path.join(dir, "..", "tests", "t10_invite", "invite.test.sql"), "utf8"));
  assert.deepEqual([every.length, tested.length, new Set([...every, ...tested]).size], [2, 2, 1]);
  assert.ok(read(FILES[8]).trimEnd().endsWith("-- ==== END BACKFILL T10-TOKENS ===="), "it is the last step of the release");
});
test("nine migrations", () => assert.equal(FILES.length, 9));
let copied = 0;
for (const file of FILES) {
  const text = read(file);
  for (const [, name] of text.matchAll(/^create or replace function ([a-z_]+\.\w+)\(/gm)) {
    const source = before.find((f) => definition(read(f), name) !== null);
    if (!source) continue; // new in this release
    copied += 1;
    test(`${file}: ${name} is the body of ${source} with only the marked parts added`, () => {
      const now = definition(text, name);
      assert.ok(now.includes("/*<T10*/"), "adds nothing");
      assert.equal(undo(now), definition(read(source), name));
      assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
    });
  }
}
test("every copied function was compared", () => assert.equal(copied, 7));
