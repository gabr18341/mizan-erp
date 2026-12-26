// The migration 20270127000001 (T014-1) copies functions that count stock, take the till's sales and close reviews. What it adds stands between /*T14>*/ and
// /*<T14*/; a text it replaces is kept in its mark, /*T14 was "<old>"*/new/*<T14*/. With the marks undone, each function must be, byte for byte, the text of
// the last migration before it that defines it (its T12, T9 marks included), and that migration must be the one its heading names (as t12-bodies.test.mjs).
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const all = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
const FILE = "20270127000001_count_at_counting.sql";
const before = all.filter((f) => f < FILE).reverse();
const COPIED = ["private.pos_doc_apply", "public.alerts_counts", "public.stock_count_post", "public.stock_count_record", "public.sync_issue_resolve"];
const NEW = ["private.stock_count_figures", "private.stock_count_late", "public.stock_count_late_sales", "public.stock_count_review"];

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
const undo = (s) => s.replace(/\/\*T14 was "([^"]*)"\*\/[\s\S]*?\/\*<T14\*\//g, "$1")
  .replace(/^\/\*T14>\*\/[\s\S]*?\/\*<T14\*\/\n/gm, "").replace(/\/\*T14>\*\/[\s\S]*?\/\*<T14\*\//g, "");
const text = read(FILE);
const names = [...text.matchAll(/^create or replace function ([a-z_]+\.\w+)\(/gm)].map((m) => m[1]);
const sourceOf = (name) => before.find((f) => definition(read(f), name) !== null);

test("it defines these functions and no other: five copied, four new", () => {
  assert.deepEqual(names.filter((n) => sourceOf(n)).sort(), COPIED);
  assert.deepEqual(names.filter((n) => !sourceOf(n)).sort(), NEW);
});
// what stands outside the function bodies, statement by statement. The two private readers are for the other functions only: nobody is granted them.
const OUTSIDE = [
  "set local lock_timeout = '5s'",
  "revoke execute on function private.stock_count_figures(uuid, uuid) from public, anon, authenticated",
  "revoke execute on function private.stock_count_late(uuid) from public, anon, authenticated",
  "revoke execute on function public.stock_count_review(uuid, uuid) from public, anon",
  "grant execute on function public.stock_count_review(uuid, uuid) to authenticated",
  "revoke execute on function public.stock_count_late_sales(uuid) from public, anon",
  "grant execute on function public.stock_count_late_sales(uuid) to authenticated",
];
const outside = (sql) => names.reduce((s, n) => s.replace(definition(s, n), () => ""), sql).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").split(";").map((s) => s.trim()).filter(Boolean);
test("it changes functions only: no table, column, policy, index, trigger or row, and exactly these rights", () => {
  assert.deepEqual(outside(text), OUTSIDE);
});
test("a right that is added, widened or lost is seen", () => {
  for (const f of ["private.stock_count_late(uuid)", "private.stock_count_figures(uuid, uuid)"]) {
    assert.notDeepEqual(outside(`${text}\ngrant execute on function ${f} to authenticated;\n`), OUTSIDE);
    assert.notDeepEqual(outside(text.replace(`${f} from public, anon, authenticated`, `${f} from public, anon`)), OUTSIDE);
  }
  assert.notDeepEqual(outside(text.replace("revoke execute on function public.stock_count_review(uuid, uuid) from public, anon;", "")), OUTSIDE);
  assert.notDeepEqual(outside(`${text}\nalter function private.stock_count_late(uuid) security invoker;\n`), OUTSIDE);
});
for (const name of COPIED) {
  test(`${name} is its latest earlier body with only the marked parts added`, () => {
    const source = sourceOf(name);
    const now = definition(text, name);
    assert.ok(now.includes("/*<T14*/"), "adds nothing");
    assert.equal(undo(now), definition(read(source), name));
    assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
  });
}
// the texts that were replaced, by their first words: one more here is a change of an old rule, to be read by a person
test("only these old texts were replaced", () => {
  const was = names.flatMap((n) => [...definition(text, n).matchAll(/\/\*T14 was "([^"]*)"\*\//g)].map((m) => `${n}: ${m[1].replace(/\s+/g, " ").trim().slice(0, 60)}`));
  assert.deepEqual(was, [
    "public.stock_count_record: perform private.lock_items(v_new); end if;",
    "public.stock_count_record: counted_at = now()",
    "public.stock_count_record: auth.uid(), now());",
    "public.stock_count_post: for r in select l.* from public.stock_count_lines l where l.",
    "public.stock_count_post: -- under the item lock: what moved after the start, in this ",
  ]);
});
