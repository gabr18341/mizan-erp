// The migration 20270128000001 (T014-3) copies three functions that post money. What it adds stands between /*T14-3>*/ and /*<T14-3*/. With the marks taken
// out, each function must be, byte for byte, the text of the last migration before it that defines it, and that migration must be the one its heading names
// (as t14-bodies.test.mjs). It replaces no old text, defines nothing new and changes nothing but these functions.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const FILE = "20270128000001_supplier_overpay.sql";
const before = fs.readdirSync(dir).filter((f) => f.endsWith(".sql") && f < FILE).sort().reverse();
const COPIED = ["private.voucher_post_core", "public.cash_checked_post", "public.supplier_payment_post"];

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
const undo = (s) => s.replace(/^\/\*T14-3>\*\/[\s\S]*?\/\*<T14-3\*\/\n/gm, "").replace(/\/\*T14-3>\*\/[\s\S]*?\/\*<T14-3\*\//g, "");
const text = read(FILE);
const names = [...text.matchAll(/^create (?:or replace )?function ([a-z_]+\.\w+)\(/gm)].map((m) => m[1]);

test("it defines these three functions and no other", () => assert.deepEqual([...names].sort(), COPIED));
test("nothing stands outside them but the lock timeout: no table, policy, row or right changes", () => {
  const rest = names.reduce((s, n) => s.replace(definition(s, n), () => ""), text).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim();
  assert.equal(rest, "set local lock_timeout = '5s';");
});
for (const name of COPIED) {
  test(`${name} is its latest earlier body with only the marked parts added`, () => {
    const source = before.find((f) => definition(read(f), name) !== null);
    const now = definition(text, name);
    assert.ok(now.includes("/*<T14-3*/"), "adds nothing");
    assert.equal(undo(now), definition(read(source), name));
    assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
  });
}
