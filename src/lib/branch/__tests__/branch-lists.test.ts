import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

// Every page of a company and what the shell's branch does to it (R42). A new page fails here until someone decides: a list of documents that
// ignores the branch shows other branches' while its neighbours do not. The queries themselves: branch-queries.test.ts.
//   narrowed: its rows follow the branch, and it says so with the way to all of them (BranchNote; a stock list through listCtx)
//   reports:  its own scope line and filter write the same ?branch= (R44)
//   whole:    company-wide data, a single record, a form or a picker; the reason
const ROOT = "src/app/(app)/[companyId]";
const NARROWED = ["", "expense", "sales", "sales/invoices", "sales/quotes", "sales/returns", "sales/receipts", "sales/customers", "sales/debts", "sales/pos-shifts", "sales/pos-review", "sales/reports",
  "purchases", "purchases/invoices", "purchases/orders", "purchases/returns", "purchases/payments", "purchases/payables", "purchases/reports",
  "accounting/journals", "accounting/vouchers", "accounting/cash",
  "inventory/transfers", "inventory/write-offs", "inventory/counts", "inventory/issue-vouchers", "inventory/receipt-vouchers", "inventory/opening", "inventory/warehouses",
  "hr/employees", "hr/advances", "hr/payroll", "hr/attendance", "hr/reports"];
const REPORTS = ["accounting/reports", "accounting/reports/[report]", "inventory/reports", "inventory/reports/[report]"];
const WHOLE: Record<string, string> = {
  "purchases/suppliers": "company-wide; its balance column says what it covers",
  "inventory/items": "company-wide; the quantity column names its branch", "inventory/items/[id]": "one item; its stock table names its branch",
  "inventory/categories": "company-wide", "inventory/units": "company-wide", "inventory/price-lists": "company-wide", "inventory/labels": "a form over the items",
  "accounting/accounts": "company-wide", "accounting/taxes": "company-wide", "accounting/periods": "company-wide", "accounting/mappings": "company-wide", "accounting/opening": "a form of the whole company",
  "accounting": "cards only", "inventory": "cards only", "hr": "cards only", "hr/settings": "company-wide", "pos": "finds this device's till",
  "sales/collect": "a form: debtors to choose from", "sales/customers/[id]/statement": "one account, whole", "purchases/suppliers/[id]/statement": "one account, whole",
};
/** One record, a form for a new one, an import, the settings. */
const byShape = (p: string) => /(^|\/)(new|import|edit|return)$/.test(p) || /\[id\]$/.test(p) || /^settings(\/|$)/.test(p);

const pages = (fs.readdirSync(ROOT, { recursive: true }) as string[]).filter((f) => path.basename(f) === "page.tsx").map((f) => (path.dirname(f) === "." ? "" : path.dirname(f).split(path.sep).join("/"))).sort();
const source = (p: string) => fs.readFileSync(path.join(ROOT, p, "page.tsx"), "utf8") + (/-vouchers$/.test(p) ? fs.readFileSync(path.join(ROOT, "inventory/voucher-page-list.tsx"), "utf8") : "");

describe("every page of a company has a decision about the shell's branch", () => {
  it("no page is without one, and none is decided twice or gone", () => {
    const decided = [...NARROWED, ...REPORTS, ...Object.keys(WHOLE)];
    expect(pages.filter((p) => !decided.includes(p) && !byShape(p))).toEqual([]);
    expect(decided.filter((p, i) => !pages.includes(p) || decided.indexOf(p) !== i)).toEqual([]);
  });
  for (const p of NARROWED) {
    it(`/${p}: reads the branch, says it is narrowed, and an empty list names the branch`, () => {
      const s = source(p);
      expect(s).toMatch(/currentBranchId\(sp|stockCtx\(companyId, sp/);
      expect(s).toMatch(/branchScope\(|listCtx\(loaded, sp/);
      if (p !== "") expect(s).toMatch(/<BranchNote|listCtx\(/); // the dashboard's is in OwnerDashboard
    });
  }
});
