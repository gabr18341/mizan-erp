// The migration 20270128000002 (T014-5) copies audit_log_list, the one function that decides what a member may read of the audit log. What it adds stands between
// /*T14-5>*/ and /*<T14-5*/. With the marks taken out it must be, byte for byte, the text of the last migration before it that defines it, so no hiding rule
// moved; and what it adds may only narrow what is read (as t14-bodies.test.mjs, t9a-bodies.test.mjs).
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const FILE = "20270128000002_audit_operations.sql";
const before = fs.readdirSync(dir).filter((f) => f.endsWith(".sql") && f < FILE).sort().reverse();
const COPIED = ["public.audit_log_list"];

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
const undo = (s) => s.replace(/^\/\*T14-5>\*\/[\s\S]*?\/\*<T14-5\*\/\n/gm, "").replace(/\/\*T14-5>\*\/[\s\S]*?\/\*<T14-5\*\//g, "");
const text = read(FILE);
const names = [...text.matchAll(/^create (?:or replace )?function ([a-z_]+\.\w+)\(/gm)].map((m) => m[1]);

test("it defines this function and no other", () => assert.deepEqual([...names].sort(), COPIED));
test("outside it stand the lock timeout and two indexes: no table, column, policy, row or right changes", () => {
  const rest = names.reduce((s, n) => s.replace(definition(s, n), () => ""), text).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").split(";").map((x) => x.trim()).filter(Boolean);
  assert.deepEqual(rest, ["set local lock_timeout = '5s'", "create index log_company_user_idx on audit.log (company_id, user_id, occurred_at desc, id desc)",
    "create index log_company_number_idx on audit.log (company_id, occurred_at desc) include (document_number) where document_number is not null"]);
});
for (const name of COPIED) {
  test(`${name} is its latest earlier body with only the marked parts added`, () => {
    const source = before.find((f) => definition(read(f), name) !== null);
    const now = definition(text, name);
    assert.ok(now.includes("/*<T14-5*/"), "adds nothing");
    assert.equal(undo(now), definition(read(source), name));
    assert.ok(text.includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
  });
}
test("both views read the log through the one statement: every condition it adds is joined with `and`, and the new view folds only what it gave", () => {
  const now = definition(text, COPIED[0]);
  const statement = now.slice(now.indexOf("from (select l.* from audit.log l"), now.indexOf("limit v_limit + 1) t;"));
  assert.ok(statement.length > 1000);
  for (const [, added] of statement.matchAll(/\/\*T14-5>\*\/([\s\S]*?)\/\*<T14-5\*\//g)) {
    let depth = 0;
    const top = added.replace(/--[^\n]*/g, "").split("").filter((c) => { if (c === "(") depth += 1; if (c === ")") { depth -= 1; return false; } return depth === 0; }).join("");
    assert.match(top.trim(), /^and /);
    assert.doesNotMatch(top, /\bor\b/);
  }
  // the only other read of the log picks moments, never a row: its result is the filter `v_at`
  assert.equal(now.match(/from audit\.log/g).length, 2);
  assert.match(now, /v_at := array\(select m\.at from \(select distinct l\.occurred_at as at from audit\.log l/);
});
