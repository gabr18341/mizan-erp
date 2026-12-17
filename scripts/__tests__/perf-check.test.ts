import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { assertLocalUrl, findSeqScans, median, parseChecks, planOfNotice, verdict } from "../perf-check";

const checksFile = fs.readFileSync(path.join(__dirname, "..", "..", "supabase", "perf", "explain_checks.sql"), "utf8");

describe("perf-check: explain_checks.sql", () => {
  const checks = parseChecks(checksFile);

  it("holds the brief's paths with their budgets (reports 3 s, the payroll run 5 s)", () => {
    const names = checks.map((c) => c.name);
    for (const n of ["report_ap_aging", "report_purchases_summary", "supplier_statement", "payroll_run_create_50", "report_payroll_summary",
                     "supplier_payment_auto_allocation", "customer_receipt_auto_allocation", "report_general_ledger_box_mgr_hidden",
                     "report_general_ledger_box_cost_restricted"]) {
      expect(names).toContain(n);
    }
    expect(checks.length).toBeGreaterThanOrEqual(25);
    for (const c of checks) expect(c.budgetMs).toBe(c.kind === "payroll" ? 5000 : 3000);
  });

  it("every check is one statement run as a fixture user", () => {
    for (const c of checks) {
      expect(["owner", "mgr", "cs", "hr", "acc", "ext"]).toContain(c.as);
      expect(c.sql).not.toMatch(/;/);
    }
  });
});

describe("perf-check: parseChecks", () => {
  it("reads the header and the statement up to the next header", () => {
    const got = parseChecks("-- intro\n-- @check a_1 | as=owner | budget_ms=3000 | kind=report\nselect 1;\n\n-- @check b | as=hr | budget_ms=5000 | kind=payroll\n-- note\nselect\n 2;\n");
    expect(got).toEqual([
      { name: "a_1", as: "owner", budgetMs: 3000, kind: "report", sql: "select 1" },
      { name: "b", as: "hr", budgetMs: 5000, kind: "payroll", sql: "select\n 2" },
    ]);
  });

  it("refuses a bad header, a duplicate, an empty check and two statements", () => {
    expect(() => parseChecks("-- @check x | as=owner | kind=report\nselect 1;")).toThrow(/bad check header/);
    expect(() => parseChecks("-- @check x | as=owner | budget_ms=1 | kind=r\nselect 1;\n-- @check x | as=owner | budget_ms=1 | kind=r\nselect 1;")).toThrow(/duplicate/);
    expect(() => parseChecks("-- @check x | as=owner | budget_ms=1 | kind=r\n")).toThrow(/no statement/);
    expect(() => parseChecks("-- @check x | as=owner | budget_ms=1 | kind=r\nselect 1; select 2;")).toThrow(/one statement/);
  });
});

describe("perf-check: plans", () => {
  const plan = {
    Plan: {
      "Node Type": "Nested Loop",
      Plans: [
        { "Node Type": "Seq Scan", "Relation Name": "journal_lines", "Actual Rows": 12 },
        { "Node Type": "Index Scan", "Relation Name": "stock_moves", "Actual Rows": 3 },
        { "Node Type": "Seq Scan", "Relation Name": "branches", "Actual Rows": 3 },
        { "Node Type": "Hash", Plans: [{ "Node Type": "Seq Scan", "Relation Name": "log", "Plan Rows": 900 }] },
      ],
    },
  };

  it("finds every Seq Scan on a big table, nested, and none on small tables", () => {
    expect(findSeqScans(plan)).toEqual([{ relation: "journal_lines", rows: 12 }, { relation: "log", rows: 900 }]);
    expect(findSeqScans([{ Plan: { "Node Type": "Index Only Scan", "Relation Name": "sales_invoices" } }])).toEqual([]);
  });

  it("reads the JSON plan of an auto_explain notice and ignores other notices", () => {
    expect(planOfNotice(`duration: 1.2 ms  plan:\n${JSON.stringify(plan)}`)).toEqual(plan);
    expect(planOfNotice("some other notice")).toBeNull();
    expect(planOfNotice("duration: 1 ms  plan:\n{not json")).toBeNull();
  });
});

describe("perf-check: verdict and guards", () => {
  it("median of the timed runs", () => {
    expect(median([5, 1, 3])).toBe(3);
    expect(median([4, 1, 3, 2])).toBe(2.5);
  });

  it("fails over budget or with a Seq Scan on a big table", () => {
    const base = { name: "x", as: "owner", kind: "report", budgetMs: 3000, runs: [], plans: 1 };
    expect(verdict({ ...base, ms: 2999, seqScans: [] })).toBe(true);
    expect(verdict({ ...base, ms: 3001, seqScans: [] })).toBe(false);
    expect(verdict({ ...base, ms: 10, seqScans: [{ relation: "stock_moves", rows: 1 }] })).toBe(false);
  });

  it("runs on a local database only", () => {
    expect(() => assertLocalUrl("postgresql://supabase_admin@127.0.0.1:54329/mizan_perf")).not.toThrow();
    expect(() => assertLocalUrl("postgresql://postgres:postgres@localhost:54322/postgres")).not.toThrow();
    expect(() => assertLocalUrl("postgresql://postgres:x@db.abcdefgh.supabase.co:5432/postgres")).toThrow(/local database only/);
  });
});
