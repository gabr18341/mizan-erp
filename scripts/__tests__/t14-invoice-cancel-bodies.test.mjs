// The migration 20270129000001 (T014-4) copies two functions that move money. What it adds stands between /*T14-4>*/ and /*<T14-4*/. With the marks taken out,
// each function must be, byte for byte, the text of the last migration before it that defines it, and that migration must be the one its heading names
// (as t14-overpay-bodies.test.mjs). It replaces no old text, defines nothing new and changes nothing but these functions.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const FILE = "20270129000001_sales_invoice_cancel_page.sql";
const before = fs.readdirSync(dir).filter((f) => f.endsWith(".sql") && f < FILE).sort().reverse();
const COPIED = ["public.cash_checked_post", "public.sales_invoice_cancel"];

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
const undo = (s) => s.replace(/^\/\*T14-4>\*\/[\s\S]*?\/\*<T14-4\*\/\n/gm, "").replace(/\/\*T14-4>\*\/[\s\S]*?\/\*<T14-4\*\//g, "");
const text = read(FILE);
const names = [...text.matchAll(/^create (?:or replace )?function ([a-z_]+\.\w+)\(/gm)].map((m) => m[1]);

test("it defines these two functions and no other", () => assert.deepEqual([...names].sort(), COPIED));
test("nothing stands outside them but the lock timeout: no table, policy, row or right changes", () => {
  const rest = names.reduce((s, n) => s.replace(definition(s, n), () => ""), text).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim();
  assert.equal(rest, "set local lock_timeout = '5s';");
});
for (const name of COPIED) {
  test(`${name} is its latest earlier body with only the marked parts added`, () => {
    const source = before.find((f) => definition(read(f), name) !== null);
    const now = definition(text, name);
    assert.ok(now.includes("/*<T14-4*/"), "adds nothing");
    assert.equal(undo(now), definition(read(source), name));
    assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
  });
}
test("a till's sale is refused first of all once the invoice is known to be posted, and no draft is", () => {
  assert.match(definition(text, "public.sales_invoice_cancel"), /if v_doc\.status = 'posted' then\n\/\*T14-4>\*\/    if v_doc\.origin = 'pos' then/);
});
