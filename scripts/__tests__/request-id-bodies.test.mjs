// 20270122000007 and 20270122000008 redefine functions whose bodies hold years of rules. Everything they add stands between /*rq>*/ and /*<rq*/;
// with those taken out, each function must be, byte for byte, the text of the last migration before them that defines it.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const FILES = ["20270122000007_create_request_id.sql", "20270122000008_draft_expected_version.sql"];
const before = fs.readdirSync(dir).filter((f) => f.endsWith(".sql") && f < FILES[0]).sort().reverse();

/** The last `create or replace function public.<name>(` of a text, to the end of its dollar-quoted body. */
function definition(text, name) {
  const start = text.lastIndexOf(`\ncreate or replace function public.${name}(`);
  if (start < 0) return null;
  const rest = text.slice(start + 1);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1);
}
/** A mark that opens a line goes with its line end; one inside a line leaves the rest of the line. */
const strip = (s) => s.replace(/^\/\*rq>\*\/[\s\S]*?\/\*<rq\*\/\n/gm, "").replace(/\/\*rq>\*\/[\s\S]*?\/\*<rq\*\//g, "");

for (const file of FILES) {
  const text = read(file);
  const names = [...text.matchAll(/^create or replace function public\.(\w+)\(/gm)].map((m) => m[1]);
  test(`${file}: ${names.length} bodies are the latest ones with only the marked lines added`, () => {
    assert.equal(names.length, file === FILES[0] ? 20 : 5);
    for (const name of names) {
      const now = definition(text, name);
      const source = before.find((f) => definition(read(f), name) !== null);
      assert.ok(now.includes("/*rq>*/"), `${name} adds nothing`);
      assert.equal(strip(now), definition(read(source), name), `${name} differs from ${source} outside the marks`);
    }
  });
}
