// The migration 20270202000005 replaces private.first_open_date. What it adds stands between /*PYR>*/ and /*<PYR*/: without it the function is, byte for byte
// but for the word volatile, the text of 20261215000002, still its latest earlier body. Nothing else is in the file but the lock timeout and one volatility.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const FILE = "20270202000005_pos_year_rollover.sql";
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const definition = (text) => /^create or replace function private\.first_open_date\([\s\S]*?^end \$\$;$/m.exec(text)?.[0] ?? null;
const text = read(FILE);
const now = definition(text);

test("first_open_date is its latest earlier body with only the marked part added", () => {
  const source = fs.readdirSync(dir).filter((f) => f.endsWith(".sql") && f < FILE).sort().reverse().find((f) => definition(read(f)) !== null);
  assert.equal(source, "20261215000002_acc_fiscal_periods.sql");
  assert.ok(now.includes("/*PYR>*/"), "adds nothing");
  assert.equal(now.replace(/^\/\*PYR>\*\/[\s\S]*?\/\*<PYR\*\/\n/m, "").replace("plpgsql volatile", "plpgsql stable"), definition(read(source)));
});
test("nothing else is in the file", () => {
  const rest = text.replace(now, () => "").replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim();
  assert.equal(rest, "set local lock_timeout = '5s'; alter function private.pos_doc_date(uuid, timestamptz) volatile;");
});
