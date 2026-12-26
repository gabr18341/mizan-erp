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
// ---------------------------------------------------------------- an addition must not switch old code off (review S5)
// The text test above proves that no old line was lost, not that it still runs. So every marked part is also read as code, without its strings and comments:
//   open     it opens an if / loop / case / begin / bracket that it does not close, or closes one it did not open: together with a later mark it wraps old lines
//   branch   an elsif / else / when of its own level: it takes cases away from the old branches after it
//   leaves   a return / raise / continue / exit outside any block of its own: nothing after it runs
//   constant a condition that is always false or always true
// A replacement ("was") is held against the text it replaces: the same openings, closings and branches as before are no change.
// The parts that do one of these on purpose are listed, with the reason; one that is not listed fails, and so does a listed one that is gone.
function codeOf(sql) {
  return sql.replace(/--[^\n]*/g, " ").replace(/\/\*[\s\S]*?\*\//g, " ").replace(/'(?:[^']|'')*'/g, "''").toLowerCase();
}
function shapeOf(sql) {
  const code = codeOf(sql);
  const stack = [], closes = [], branches = [], leaves = [];
  for (const [t] of code.matchAll(/\bend\s+(?:if|loop|case)\b|\bend\b|\b(?:if|elsif|else|when|loop|case|begin|exception|return|raise|continue|exit)\b|[()]/g)) {
    const w = t.replace(/\s+/g, " ");
    if (w === "(" || w === "if" || w === "loop" || w === "case" || w === "begin") stack.push(w);
    else if (w === ")" || w.startsWith("end")) { if (stack.length > 0) stack.pop(); else closes.push(w); }
    else if (stack.length === 0) (["return", "raise", "continue", "exit"].includes(w) ? leaves : branches).push(w);
  }
  // "exit when x" / "continue when x" leave on a condition; the when is theirs
  const conditional = [...code.matchAll(/\b(?:exit|continue)\s+when\b/g)].length;
  const constant = /\b(?:if|elsif|when|and|where|while|or)\s+(?:not\s+)?\(?\s*(?:true|false)\s*\)?\s*(?:then|loop|;|\)|$|and\b|or\b)|\b(\d+)\s*(?:=|<>)\s*\d+\s*(?:then|and|or)\b/m.test(code);
  return { opens: [...closes, ...stack].join(" "), branches: branches.slice(conditional).join(" "), leaves: conditional >= leaves.length ? "" : leaves.join(" "), constant };
}
function suspects(body) {
  const out = [];
  for (const m of body.matchAll(/\/\*T12 was "([^"]*)"\*\/([\s\S]*?)\/\*<T12\*\/|\/\*T12>\*\/([\s\S]*?)\/\*<T12\*\//g)) {
    const old = shapeOf(m[1] ?? ""), now = shapeOf(m[2] ?? m[3]);
    const why = [now.opens !== old.opens && "open", now.branches !== old.branches && "branch", now.leaves !== old.leaves && "leaves", now.constant && !old.constant && "constant"].filter(Boolean);
    if (why.length > 0) out.push(`${why.join("+")}: ${(m[2] ?? m[3]).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim().slice(0, 90)}`);
  }
  return out;
}
const ON_PURPOSE = {
  "private.apply_stock_move": [
    // a delivery and its reversal move goods whose cost the invoice took: the averaging of the "else" after it is not for them
    "branch: elsif v_phys then v_c := round(p_cost_amount / v_n, 10); v_amt := case when v_in then p_co",
    // around the insert of the balance and of the stock move: a reservation moves no goods. Any other move type runs them as before
    "open: if not v_pool then",
    "open: end if;",
  ],
  // one more kind of slip in the list of the kinds
  "public.report_stock_slips": ["branch: when 'delivery_note' then array['delivery_note']"],
  // one condition in two marks, "if v_fid is not null and (exists (<old>) or exists (<reservations>)) then": wider than the old one, never narrower
  "public.sales_return_post": [
    "open: if v_later then select m.created_at, m.id into v_fc, v_fid from public.stock_reservation_m",
    "open: (x.created_at, x.id) > (v_fc, v_fid) and kc.cost_diff_amount <> 0) or exists (select 1 fro",
  ],
};
test("no marked part wraps, skips or switches off the code it stands in, but for the listed ones", () => {
  const found = {};
  for (const file of FILES) {
    const text = read(file);
    for (const [, name] of text.matchAll(/^create or replace function ([a-z_]+\.\w+)\(/gm)) {
      if (!before.some((f) => definition(read(f), name) !== null)) continue;
      const list = suspects(definition(text, name));
      if (list.length > 0) found[name] = list;
    }
  }
  assert.deepEqual(found, ON_PURPOSE);
});
test("the check itself: what it must catch and what it must let through", () => {
  const T = (s) => `/*T12>*/${s}/*<T12*/`;
  assert.match(suspects(`${T("if false then")}\n perform private.assert_period_open(c, d);\n${T("end if;")}`).join("|"), /^open\+constant: if false then\|open: end if;$/);
  assert.match(suspects(`${T("if v_later then")}\n perform x();\n${T("end if;")}`).join("|"), /^open: if v_later then\|open: end if;$/);
  assert.match(suspects(T("if false then perform y(); end if;")).join(), /^constant/);
  assert.match(suspects(T("return null;")).join(), /^leaves/);
  assert.match(suspects(T("elsif v_x then perform y();")).join(), /^branch/);
  assert.match(suspects(`where a ${T("and (")} b ${T(")")}`).join("|"), /^open: and \(\|open: \)$/);
  assert.match(suspects('/*T12 was "if v_a then"*/if v_a and false then/*<T12*/').join(), /^constant/);
  assert.deepEqual(suspects(T("if v_x then return null; end if; v_y := case when v_x then 1 else 2 end; -- else return")), []);
  assert.deepEqual(suspects(T("for r in select 1 loop exit when r.a; continue when r.b; end loop;")), []);
  assert.deepEqual(suspects('/*T12 was "if v_a then"*/if v_a and v_b then/*<T12*/'), []);
});
// Every replaced text beside what replaced it (review R2: one mark that puts a weaker line in the place of an old one is not judged above). The list is a file, so a
// change to any of them shows in the review of that file. To renew it after a change that is meant: UPDATE_T12_MARKS=1 node --test scripts/__tests__/t12-bodies.test.mjs
test("every replaced text and its replacement are the ones listed in t12-marks.txt", () => {
  const list = FILES.flatMap((file) => {
    const text = read(file);
    return [...text.matchAll(/^create or replace function ([a-z_]+\.\w+)\(/gm)].flatMap(([, name]) =>
      [...definition(text, name).matchAll(/\/\*T12 was "([^"]*)"\*\/([\s\S]*?)\/\*<T12\*\//g)].map((m) => `=== ${name}\n--- was\n${m[1]}\n+++ is\n${m[2]}\n`));
  }).join("\n");
  const at = path.join(path.dirname(fileURLToPath(import.meta.url)), "t12-marks.txt");
  if (process.env.UPDATE_T12_MARKS === "1" && !process.env.CI) fs.writeFileSync(at, list);
  assert.equal(list, fs.readFileSync(at, "utf8"));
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
