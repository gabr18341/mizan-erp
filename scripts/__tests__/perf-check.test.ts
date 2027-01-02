import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { assertLocalUrl, BIG_TABLES, findSeqScans, findTenantLeaks, median, parseChecks, planOfNotice, slower, verdict } from "../perf-check";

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
    // tighter than the brief, never wider: three reports that grew many times over under 3 s (T012), the audit log as operations (T014-5), the later receipts, the claims and the distributed expenses (T013)
    const tighter: Record<string, number> = { report_stock_balances: 600, report_stock_valuation: 300, report_negative_stock: 100, audit_operations: 1000, audit_operations_restricted: 2000,
      audit_operations_type: 1000, audit_operations_number: 1500, audit_operations_member_without_rows: 500,
      audit_operations_hidden_number: 1500, audit_operations_absent_number: 1500, audit_operations_hidden_type: 200, audit_operations_entries_restricted: 3000,
      report_unreceived_purchases: 1000, report_unreceived_purchases_item: 1000, receipt_load: 300, receipt_note_post_20_lines: 800,
      purchase_claim_post_200_lines: 1500, purchase_claim_post_200_lines_expenses: 1500, purchase_claim_cancel_200_lines: 1500, purchase_claim_post_20_lines: 800,
      expense_distribution_post_200_lines: 1500, expense_distribution_cancel_200_lines: 1500, expense_distributions_read: 1000, report_unallocated_import_expenses: 1000, report_import_costs: 1000, report_import_expenses: 1000,
      import_expense_post_bill: 300, supplier_payment_names_a_bill: 500 };
    for (const n of Object.keys(tighter)) expect(names).toContain(n);
    for (const c of checks) expect(c.budgetMs, c.name).toBe(tighter[c.name] ?? (c.kind === "payroll" ? 5000 : 3000));
  });

  it("the audit log's checks call nine times in one session (a plan kept from the sixth call on made them 9 to 40 s)", () => {
    for (const c of checks.filter((x) => x.name.startsWith("audit_"))) expect(c.calls, c.name).toBe(9);
    expect(slower([10, 11, 12, 11, 9000, 9100, 9050])).toBe(9050);
    expect(slower([30, 10, 12])).toBe(12);
    expect(() => parseChecks("-- @check x | as=owner | budget_ms=1 | kind=r | calls=5\nselect 1;")).toThrow(/bad check header/);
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
    expect(findSeqScans(plan)).toEqual([{ relation: "journal_lines", rows: 12, why: "seq_scan" }, { relation: "log", rows: 900, why: "seq_scan" }]);
    expect(findSeqScans([{ Plan: { "Node Type": "Index Only Scan", "Relation Name": "sales_invoices" } }])).toEqual([]);
  });

  it("reads the JSON plan of an auto_explain notice and ignores other notices", () => {
    expect(planOfNotice(`duration: 1.2 ms  plan:\n${JSON.stringify(plan)}`)).toEqual(plan);
    expect(planOfNotice("some other notice")).toBeNull();
    expect(planOfNotice("duration: 1 ms  plan:\n{not json")).toBeNull();
  });
});

describe("perf-check: reads across companies (fix round 1, I3)", () => {
  const rows = { journal_lines: 1000, stock_move_costs: 500 };
  const unique = new Set(["journal_lines_pkey", "stock_move_costs_pkey"]);
  const scan = (x: Record<string, unknown>) => ({ Plan: { "Node Type": "Nested Loop", Plans: [x] } });

  it("covers the line and cost tables too", () => {
    for (const t of ["stock_move_costs", "sales_invoice_lines", "purchase_invoice_lines", "document_payments"]) expect(BIG_TABLES.has(t)).toBe(true);
  });

  it("a read bound to company_id within the company's rows passes", () => {
    expect(findTenantLeaks(scan({ "Node Type": "Index Scan", "Relation Name": "journal_lines", "Index Name": "journal_lines_account_date_idx",
      "Index Cond": "((company_id = $1) AND (account_id = $2))", "Actual Rows": 900, "Rows Removed by Filter": 50 }), rows, unique)).toEqual([]);
    expect(findTenantLeaks(scan({ "Node Type": "Bitmap Heap Scan", "Relation Name": "journal_lines", "Recheck Cond": "(account_id = $2)",
      "Actual Rows": 10, Plans: [{ "Node Type": "Bitmap Index Scan", "Index Cond": "((company_id = $1) AND (account_id = $2))" }] }), rows, unique)).toEqual([]);
  });

  it("a row by a unique key passes; a unique index read without a condition (the whole index) does not", () => {
    expect(findTenantLeaks(scan({ "Node Type": "Index Scan", "Relation Name": "stock_move_costs", "Index Name": "stock_move_costs_pkey",
      "Index Cond": "(move_id = m.id)", "Actual Rows": 1 }), rows, unique)).toEqual([]);
    expect(findTenantLeaks(scan({ "Node Type": "Index Only Scan", "Relation Name": "stock_move_costs", "Index Name": "stock_move_costs_pkey",
      "Actual Rows": 1200 }), rows, unique)).toEqual([{ relation: "stock_move_costs", rows: 1200, why: "no_company" }]);
  });

  it("a scan that never names company_id, or reads more than the company holds, is a leak", () => {
    expect(findTenantLeaks(scan({ "Node Type": "Index Scan", "Relation Name": "journal_lines", "Index Name": "journal_lines_entry_idx",
      "Index Cond": "(entry_id = c.entry_id)", "Actual Rows": 2 }), rows, unique)).toEqual([{ relation: "journal_lines", rows: 2, why: "no_company" }]);
    expect(findTenantLeaks(scan({ "Node Type": "Seq Scan", "Relation Name": "journal_lines", "Filter": "(company_id = $1)",
      "Actual Rows": 1000, "Rows Removed by Filter": 300 }), rows, unique)).toEqual([{ relation: "journal_lines", rows: 1300, why: "beyond_company" }]);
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
