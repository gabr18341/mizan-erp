// The migration 20270204000001 (YR-1) copies the two functions that say what is still owed. What it adds stands between /*YR1>*/ and /*<YR1*/: without it each
// function is, byte for byte, the text of the last migration before it that defines it, the one its heading names. It also holds the four places that order
// open items, the two lists and the two payment plans, to ONE order, so that a later copy of any of them cannot bring the tie back.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const FILE = "20270204000001_open_items_tie.sql";
const files = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort().reverse();
const COPIED = { "private.customer_open_items": "20270113000018_sales_ar_aging_perf.sql", "private.supplier_open_items": "20270121000002_pur_invoice_due_date.sql" };

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1);
}
const text = read(FILE);

test("nothing stands outside the two functions but the lock timeout and their revokes", () => {
  const rest = Object.keys(COPIED).reduce((s, n) => s.replace(definition(s, n), () => ""), text).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim();
  assert.equal(rest, ["set local lock_timeout = '5s';", ...Object.keys(COPIED).map((n) => `revoke execute on function ${n}(uuid, uuid, uuid[]) from public, anon, authenticated;`)].join(" "));
});
for (const [name, source] of Object.entries(COPIED)) {
  test(`${name} is its latest earlier body with only the marked parts added`, () => {
    assert.equal(files.find((f) => f < FILE && definition(read(f), name) !== null), source);
    const now = definition(text, name);
    assert.ok(now.includes("/*YR1>*/"), "adds nothing");
    assert.equal(now.replace(/\/\*YR1>\*\/[\s\S]*?\/\*<YR1\*\//g, ""), definition(read(source), name));
    assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
  });
}
test("the lists and the payment plans, as they stand today, order by the same keys", () => {
  const latest = (name) => definition(read(files.find((f) => definition(read(f), name) !== null)), name).replace(/\/\*[\s\S]*?\*\//g, "").replace(/\s+/g, " ");
  for (const name of Object.keys(COPIED)) {
    for (const a of ["s", "z"]) {
      assert.ok(latest(name).includes(`${a}.due nulls last, ${a}.dt, (${a}.kind = 'invoice'), ${a}.pa, ${a}.num collate "C", ${a}.id`), `${name}: ${a}`);
    }
  }
  for (const name of ["public.customer_receipt_post", "public.supplier_payment_post"]) {
    assert.ok(latest(name).includes(`order by x.due nulls last, x.dt, x.k, x.pa, x.num collate "C", x.id`), name);   // k: 1 for an invoice, 0 for any other debt
  }
});
