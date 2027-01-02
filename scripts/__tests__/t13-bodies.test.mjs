// The migrations of T013 copy functions that post money and stock. PR n stands its additions between /*T13-n>*/ and /*<T13-n*/; a text it replaces is kept in its
// mark, /*T13-n was "<old>"*/new/*<T13-n*/. With the marks undone, each function must be, byte for byte, the text of the last migration before that PR which defines
// it, and that migration must be the one its heading names (as t12-bodies.test.mjs). A later PR adds its entry to PRS and nothing else.
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const dir = path.join(here, "..", "..", "supabase", "migrations");
const read = (f) => fs.readFileSync(path.join(dir, f), "utf8");
const all = fs.readdirSync(dir).filter((f) => f.endsWith(".sql")).sort();
/** `copied`: every existing function the PR redefines; `created`: every new one. */
const PRS = [
  { n: 1, files: /^20270130\d{6}_/,
    copied: ["public.audit_log_list", "public.purchase_invoice_cancel", "public.purchase_invoice_post", "public.purchase_invoice_save_draft", "public.purchase_return_post",
      "public.report_stock_slips", "public.role_override_set", "public.warehouse_upsert"],
    created: ["private.purchase_document_guard", "private.receipt_note_issue"] },
  { n: 2, files: /^20270131\d{6}_/,
    copied: ["private.apply_stock_move", "private.stock_count_figures", "public.account_mapping_set", "public.branch_upsert", "public.item_upsert", "public.purchase_invoice_cancel",
      "public.purchase_invoice_post", "public.purchase_invoice_save_draft", "public.purchase_order_from_shortages", "public.purchase_order_save", "public.purchase_return_post",
      "public.report_stock_slips", "public.report_stock_valuation", "public.unit_upsert", "public.warehouse_upsert"],
    created: ["private.order_line_refresh", "private.purchase_last_value_event", "private.purchase_receipt_refresh", "private.receipt_note_json", "private.receipt_reader",
      "public.receipt_load", "public.receipt_note_post", "public.receipt_note_reverse", "public.report_unreceived_purchases"] },
  { n: 3, files: /^2027020200000[1-4]_/,   // 20270202000005 is not of T013 (pos-year-bodies.test.mjs)
    copied: ["private.purchase_last_value_event", "public.account_mapping_set", "public.branch_upsert", "public.opening_stock_undo", "public.purchase_invoice_cancel", "public.purchase_return_post",
      "public.receipt_note_reverse", "public.report_purchases_summary", "public.report_tax"],
    created: ["private.purchase_claim_settlement_issue", "private.purchase_currency_share", "private.purchase_value_spread", "private.purchase_value_unspread", "public.purchase_claim_cancel",
      "public.purchase_claim_post", "public.purchase_claim_settle", "public.purchase_claim_settlement_cancel"] },
  { n: 4, files: /^20270203\d{6}_/,
    copied: ["private.purchase_last_value_event", "private.purchase_value_unspread"],
    created: ["private.distribution_guard", "private.expense_distribution_undo", "private.expense_entry_tax", "private.import_account_guard", "private.purchase_goods_lock", "private.purchase_import_guard",
      "public.expense_distribution_cancel", "public.expense_distribution_post", "public.expense_distributions_read", "public.import_account_set", "public.purchase_import_set",
      "public.report_unallocated_import_expenses"] },
  { n: "4b", files: /^20270205\d{6}_/,
    copied: ["private.import_account_guard", "private.supplier_open_items", "private.voucher_post_core", "public.alerts_counts", "public.cash_checked_post", "public.expense_distribution_post",
      "public.report_ap_aging", "public.report_tax", "public.report_unallocated_import_expenses", "public.supplier_payment_post"],
    created: ["public.import_expense_cancel", "public.import_expense_post"] },
  { n: "5a", files: /^20270206\d{6}_/, copied: ["public.purchase_claim_post", "public.receipt_note_reverse"], created: [] },
  { n: "5b", files: /^20270207\d{6}_/, copied: ["public.report_item_card"], created: ["public.report_import_costs", "public.report_import_expenses"] },
  { n: "5c", files: /^20270208\d{6}_/, copied: ["public.report_item_profitability"], created: [] },
];

function definition(text, name) {
  const at = [...text.matchAll(new RegExp(`^create (or replace )?function ${name.replace(".", "\\.")}\\(`, "gm"))].at(-1);
  if (!at) return null;
  const rest = text.slice(at.index);
  const tag = /^as (\$\w*\$)$/m.exec(rest);
  return rest.slice(0, rest.indexOf(`${tag[1]};`, tag.index + tag[0].length) + tag[1].length + 1).replace(/^create function/, "create or replace function");
}
const undo = (s, n) => s.replace(new RegExp(`/\\*T13-${n} was "([^"]*)"\\*/[\\s\\S]*?/\\*<T13-${n}\\*/`, "g"), (_, old) => old)
  .replace(new RegExp(`^/\\*T13-${n}>\\*/(?:(?!/\\*<T13-${n}\\*/)[\\s\\S])*/\\*<T13-${n}\\*/\\n`, "gm"), "").replace(new RegExp(`/\\*T13-${n}>\\*/[\\s\\S]*?/\\*<T13-${n}\\*/`, "g"), "");
// the one text that cannot hold a mark: c_hidden is a JSON literal, so its new names stand on lines of their own
const HIDDEN = `,
                            "receipt_notes", "receipt_note_lines", "receipt_note_line_costs", "purchase_line_receipts", "purchase_line_costs", "purchase_invoice_receipts",
                            "purchase_expenses", "purchase_cost_spreads", "item_value_shifts", "purchase_claims", "purchase_claim_lines", "purchase_claim_settlements"]`;

// an addition must not switch old code off: every marked part is read as code (the check of t12-bodies.test.mjs, where it is explained and itself tested)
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
  const constant = /\b(?:if|elsif|when|and|where|while|or)\s+(?:not\s+)?\(?\s*(?:true|false)\s*\)?\s*(?:then|loop|;|\)|$|and\b|or\b)|\b(\d+)\s*(?:=|<>)\s*\d+\s*(?:then|and|or)\b/m.test(code);
  return { opens: [...closes, ...stack].join(" "), branches: branches.join(" "), leaves: leaves.join(" "), constant };
}
function suspects(body, n) {
  const out = [];
  for (const m of body.matchAll(new RegExp(`/\\*T13-${n} was "([^"]*)"\\*/([\\s\\S]*?)/\\*<T13-${n}\\*/|/\\*T13-${n}>\\*/([\\s\\S]*?)/\\*<T13-${n}\\*/`, "g"))) {
    const old = shapeOf(m[1] ?? ""), now = shapeOf(m[2] ?? m[3]);
    const why = [now.opens !== old.opens && "open", now.branches !== old.branches && "branch", now.leaves !== old.leaves && "leaves", now.constant && !old.constant && "constant"].filter(Boolean);
    if (why.length > 0) out.push(`${why.join("+")}: ${(m[2] ?? m[3]).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim().slice(0, 90)}`);
  }
  return out;
}
/** The marked parts that wrap, branch or leave on purpose, with the reason. */
const ON_PURPOSE = {
  // one more source in the list of the filter's sources: an arm of the CASE that stands there
  "2 public.report_stock_slips": ["branch: when 'receipt_note' then array['receipt_note']"],
  // one source of days more, and the two become one row a line, the latest: the old query stands whole as the second arm of the union that the two marks close around it
  "3 private.purchase_last_value_event": ["open: select distinct on (q.line_id) q.line_id, q.event_date, q.what from ( select cl.invoice_li",
    "open: ) q order by q.line_id, q.event_date desc, q.what"],
  // the price credit of a purchase received later has an arm of its own, before the one of an immediate purchase, which would share it by another rule
  "3 public.purchase_return_post": ["branch: if v_inv.receipt_mode = 'later' then for r in select x from jsonb_array_elements(v_rows) x"],
  // one more action of the door: an arm in the list of actions and an arm where they are called; this list sees their first 90 letters, the test below the whole of each
  "4b public.cash_checked_post": [`branch: when 'import_expense_post' then '{"expense":"object"}'`,
    "branch: when 'import_expense_post' then v_res := public.import_expense_post(p_company_id, p_args -"],
};

const marks = [];
for (const { n, files, copied, created } of PRS) {
  const mine = all.filter((f) => files.test(f)), before = all.filter((f) => f < mine[0]).reverse();
  const names = mine.flatMap((f) => [...read(f).matchAll(/^create (?:or replace )?function ([a-z_]+\.\w+)\(/gm)].map((m) => ({ f, name: m[1] })));
  test(`PR ${n}: it redefines and creates these functions, each once, and no other`, () => {
    assert.deepEqual(names.map((x) => x.name).filter((x) => before.some((f) => definition(read(f), x) !== null)).sort(), copied);
    assert.deepEqual(names.map((x) => x.name).filter((x) => !before.some((f) => definition(read(f), x) !== null)).sort(), created);
  });
  for (const { f, name } of names) {
    const source = before.find((b) => definition(read(b), name) !== null);
    if (!source) continue;
    test(`${f}: ${name} is the body of ${source} with only the marked parts added`, () => {
      const now = definition(read(f), name);
      assert.ok(now.includes(`/*<T13-${n}*/`), "adds nothing");
      let was = undo(now, n);
      if (n === 1 && name === "public.audit_log_list") {
        assert.equal(was.split(HIDDEN).length, 2);
        was = was.replace(HIDDEN, "]");
      }
      assert.equal(was, definition(read(source), name));
      assert.ok(read(f).includes(`-- ================================================================ ${name} (latest earlier body: ${source})\n`), "its heading names another file");
      assert.deepEqual(suspects(now, n), ON_PURPOSE[`${n} ${name}`] ?? [], "a marked part wraps, skips or switches off the code it stands in");
    });
    for (const m of definition(read(f), name).matchAll(new RegExp(`/\\*T13-${n} was "([^"]*)"\\*/([\\s\\S]*?)/\\*<T13-${n}\\*/`, "g"))) marks.push(`=== T13-${n} ${name}\n--- was\n${m[1]}\n+++ is\n${m[2]}\n`);
  }
}
// Every replaced text beside what replaced it: a weaker line in the place of an old one shows in the review of this file. After a change that is meant:
// UPDATE_T13_MARKS=1 node --test scripts/__tests__/t13-bodies.test.mjs
test("every replaced text and its replacement are the ones listed in t13-marks.txt", () => {
  const at = path.join(here, "t13-marks.txt"), list = marks.join("\n");
  if (process.env.UPDATE_T13_MARKS === "1" && !process.env.CI) fs.writeFileSync(at, list);
  assert.equal(list, fs.readFileSync(at, "utf8"));
});
test("the backfill of 1144 is one text wherever it runs", () => {
  const blocks = (s) => s.match(/^-- ==== BEGIN BACKFILL T13-1144 ====\n[\s\S]*?^-- ==== END BACKFILL T13-1144 ====$/gm) ?? [];
  const every = [...all.flatMap((f) => blocks(read(f))), ...blocks(fs.readFileSync(path.join(dir, "..", "tests", "t13_later_state", "state.test.sql"), "utf8"))];
  assert.equal(every.length, 3);
  assert.equal(new Set(every).size, 1);
});
test("the backfill of 1156 is one text wherever it runs", () => {
  const blocks = (s) => s.match(/^-- ==== BEGIN BACKFILL T13-1156 ====\n[\s\S]*?^-- ==== END BACKFILL T13-1156 ====$/gm) ?? [];
  const every = [...all.flatMap((f) => blocks(read(f))), ...blocks(fs.readFileSync(path.join(dir, "..", "tests", "t13_claims_who", "account.test.sql"), "utf8"))];
  assert.equal(every.length, 3);
  assert.equal(new Set(every).size, 1);
});
test("the accounts of import expenses of existing companies: the test runs the migration's text", () => {
  const block = (s) => /^-- ==== BEGIN BACKFILL T13-512 ====\n[\s\S]*?^-- ==== END BACKFILL T13-512 ====$/m.exec(s)?.[0];
  const mine = block(read("20270203000002_import_accounts.sql"));
  assert.ok(mine);
  assert.equal(block(fs.readFileSync(path.join(dir, "..", "tests", "t13_import", "import.test.sql"), "utf8")), mine);
});
// An immediate purchase and a return without an invoice post what they posted: only these five texts are replaced, and each keeps the old one for whoever is not `later`
test("PR 3 replaces exactly five texts of purchase_return_post", () => {
  const body = definition(read(all.find((x) => /^20270202000004_/.test(x))), "public.purchase_return_post");
  const was = [...body.matchAll(/\/\*T13-3 was "([^"]*)"\*\/([\s\S]*?)\/\*<T13-3\*\//g)].map((m) => [m[1].trim().replace(/\s+/g, " "), m[2]]);
  assert.equal(was.length, 5);
  assert.match(was[0][0], /^-- a purchase received later: .* if v_inv\.receipt_mode = 'later' then raise exception .*'later_invoice'.* end if;$/);
  assert.equal(was[0][1], "");
  for (const [old, now] of was.slice(1, 4)) assert.equal(now, old.replace(/^if /, "if v_inv.receipt_mode is distinct from 'later' and "));
  assert.deepEqual(was[4], ["'batch_id', v_ol.batch_id,", "'batch_id', case when v_inv.receipt_mode = 'later' then (v_line ->> 'batch_id')::uuid else v_ol.batch_id end,"]);
});
// ON_PURPOSE compares the first 90 letters of a part: what stands after them, in the door that asks about a box below zero, is held here
test("PR 4b adds exactly two arms to cash_checked_post, and nothing in them but the new action", () => {
  const body = definition(read(all.find((x) => /^20270205000003_/.test(x))), "public.cash_checked_post");
  const parts = [...body.matchAll(/\/\*T13-4b(?:>| was)[\s\S]*?\/\*<T13-4b\*\//g)].map(([m]) => m.replace(/--[^\n]*/g, " ").replace(/\/\*[\s\S]*?\*\//g, " ").replace(/\s+/g, " ").trim());
  assert.deepEqual(parts, [`when 'import_expense_post' then '{"expense":"object"}'`,
    "when 'import_expense_post' then v_res := public.import_expense_post(p_company_id, p_args -> 'expense'); v_ekey := 'entry_id';"]);
});
test("the customs account of existing companies: the test runs the migration's text", () => {
  const block = (s) => /^-- ==== BEGIN BACKFILL T13-CUSTOMS ====\n[\s\S]*?^-- ==== END BACKFILL T13-CUSTOMS ====$/m.exec(s)?.[0];
  const mine = block(read("20270205000001_purchase_expenses.sql"));
  assert.ok(mine);
  assert.equal(block(fs.readFileSync(path.join(dir, "..", "tests", "t13_expense_due", "customs.test.sql"), "utf8")), mine);
});
test("PR 1, file 2 changes functions alone: no table, column, policy, row or right but the new function's", () => {
  const f = all.find((x) => /^20270130000002_/.test(x)), text = read(f);
  const rest = [...text.matchAll(/^create (?:or replace )?function ([a-z_]+\.\w+)\(/gm)].reduce((s, [, x]) => s.replace(definition(s, x), () => ""), text).replace(/--[^\n]*/g, "").replace(/\s+/g, " ").trim();
  assert.equal(rest, "set local lock_timeout = '5s'; revoke execute on function private.receipt_note_issue(uuid, uuid, date) from public, anon, authenticated;");
});
test("the names of what is hidden with a purchase are the same in the list, in its two copies and in the index", () => {
  const text = read(all.find((x) => /^20270130000001_/.test(x))), plain = text.replace(/\/\*<?T13-1>?\*\//g, "");
  const hidden = Object.values(JSON.parse(/c_hidden constant jsonb := '(\{[\s\S]*?\})';/.exec(plain)[1])).flat(), names = hidden.map((t) => `'${t}'`);
  assert.equal(new Set(hidden).size, hidden.length);
  const lists = [...plain.matchAll(/(?:x\.table_name| where table_name) in \(([^)]*)\)/g)].map((m) => m[1].split(", ").sort());
  assert.equal(lists.length, 3);
  for (const l of lists) assert.deepEqual(l, [...names].sort());
});
