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
/** The one list of what is hidden as a main document, in its order. */
const hidden = () => Object.values(JSON.parse(/c_hidden constant jsonb := '(\{[\s\S]*?\})';/.exec(text)[1])).flat();
const names = [...text.matchAll(/^create (?:or replace )?function ([a-z_]+\.\w+)\(/gm)].map((m) => m[1]);

test("it defines this function and no other", () => assert.deepEqual([...names].sort(), COPIED));
test("outside it stand the lock timeout and three indexes: no table, column, policy, row or right changes", () => {
  const rest = names.reduce((s, n) => s.replace(definition(s, n), () => ""), text).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").split(";").map((x) => x.trim()).filter(Boolean);
  assert.deepEqual(rest, ["set local lock_timeout = '5s'", "create index log_company_user_idx on audit.log (company_id, user_id, occurred_at desc, id desc)",
    "create index log_company_number_idx on audit.log (company_id, occurred_at desc) include (document_number, table_name, action, record_id, user_id, id) where document_number is not null",
    `create index log_company_hidden_idx on audit.log (company_id, (occurred_at - timestamptz '2000-01-01 00:00:00+00'), table_name) include (user_id) where table_name in (${hidden().map((t) => `'${t}'`).join(", ")})`]);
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
  // the other reads of the log: the choice of the moments, and lookups that give no row: is a hidden document in it, which kind has an attachment, does another row
  // lead, when was an opening applied, the lowest id of an operation
  assert.equal(now.match(/from audit\.log l\b/g).length, 2);
  assert.match(now, /v_at := array\(\s*select c\.at\s+from \(select l\.occurred_at as at, l\.user_id as u,/);
  assert.deepEqual([...now.matchAll(/(?:from|join) audit\.log (\w)\b/g)].map((m) => m[1]).sort(), ["b", "d", "l", "l", "x", "x", "x", "x"]);
});
test("the names of the hidden main documents are the same in the list, in the index and in the two places that ask it", () => {
  const names = hidden().map((t) => `'${t}'`).join(", ");
  assert.ok(hidden().length > 15 && new Set(hidden()).size === hidden().length);
  assert.equal(text.split(`x.table_name in (${names})`).length - 1, 2);
  assert.equal(text.split(` where table_name in (${names});`).length - 1, 1);
  assert.equal(text.match(/table_name = any \(v_no\)/g).length, 2);
});
test("the search for the moments leaves out what the reader may not read and a till's sign of life, by itself: the statement after it would only make it slow", () => {
  const now = definition(text, COPIED[0]);
  const search = now.slice(now.indexOf("v_at := array("), now.indexOf("exit when cardinality(v_at) = 0;"));
  const beat = (l) => `${l}.action = 'update' and ${l}.table_name in ('pos_terminals', 'company_members') and ${l}.old_data - c_beat = ${l}.new_data - c_beat`;
  for (const part of ["and l.table_name <> all (v_no)", "and (v_cost or l.table_name <> 'journal_entries' or l.record_id <> all (v_ces))", `not (${beat("l")})`, `not (${beat("b")})`]) assert.ok(search.includes(part), part);
  assert.ok(now.includes(`and not (v_ops and ${beat("l")})`), "the statement uses the same text");
});
test("every call is planned for its own filters and rights: a kept plan took 9 to 40 s from a session's sixth call on", () => {
  assert.match(definition(text, COPIED[0]), /set search_path = ''\/\*T14-5>\*\/ set plan_cache_mode = 'force_custom_plan'\/\*<T14-5\*\//);
});
