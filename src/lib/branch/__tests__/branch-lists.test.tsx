import fs from "node:fs";
import path from "node:path";
import { createTranslator } from "next-intl";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

const at = vi.hoisted(() => ({ client: null as unknown, shell: null as unknown }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("not found"); }, redirect: () => {}, useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => at.client }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => at.shell }));

import { sampleShell } from "@/app/design/sample";
import { BranchNote } from "@/components/BranchNote";
import { restDouble } from "./rest-double";

// Every page of a company and what the shell's branch does to it (R42). A new page fails here until someone decides: a list of documents that
// ignores the branch shows other branches' while its neighbours do not. Each narrowed page is then really run, with ?branch= and without, over the
// real client: what it ASKS the database is what is checked, so a page that says it is narrowed and forgets to pass the branch fails.
// What each condition keeps: branch-queries.test.ts.
const ROOT = path.resolve("src/app/(app)/[companyId]");
const C = sampleShell.company.id, [A, B] = sampleShell.branches.map((b) => b.id);
const eq = new RegExp(`branch_id=eq\\.${B}`);
const ids = new RegExp(`"branch_ids":\\["${B}"\\]`);
type Asks = Record<string, RegExp>;
/** The page → each read of its list (`table?` or `rpc/name `, the start of the request) and how the branch must be in it. `?x=y` = that tab. */
const NARROWED: Record<string, Asks> = {
  "": { "rpc/report_owner_dashboard ": ids, "rpc/report_sales_summary ": ids, "rpc/report_income_ranges ": ids },
  expense: { "vouchers?": eq },
  sales: { "sales_invoices?": eq, "sync_issues?": eq },
  "sales/invoices": { "sales_invoices?": eq }, "sales/invoices?tab=drafts": { "sales_invoices?": eq }, "sales/invoices?tab=undelivered": { "sales_invoices?": eq },
  "sales/quotes": { "sales_quotes?": eq }, "sales/quotes?status=sent": { "sales_quotes?": eq },
  "sales/returns": { "sales_returns?": eq }, "sales/receipts": { "vouchers?": eq },
  "sales/customers": { "customers?": new RegExp(`here\\.branch_id=eq\\.${B}.*or=\\(all_branches\\.is\\.true,here\\.not\\.is\\.null\\)`) },
  "sales/debts": { "rpc/report_ar_aging ": ids },
  "sales/pos-shifts": { "pos_shifts?": eq }, "sales/pos-review": { "sync_issues?": eq }, "sales/pos-review?tab=done": { "sync_issues?": eq },
  "sales/reports": { "rpc/report_sales_summary ": ids }, "sales/reports?group=profit": { "rpc/report_item_profitability ": ids },
  purchases: { "purchase_invoices?": eq },
  "purchases/invoices": { "purchase_invoices?": eq }, "purchases/invoices?tab=drafts": { "purchase_invoices?": eq },
  "purchases/orders": { "purchase_orders?": eq }, "purchases/orders?tab=all": { "purchase_orders?": eq },
  "purchases/claims": { "purchase_claims?": eq }, "purchases/claims?tab=all": { "purchase_claims?": eq },
  "purchases/returns": { "purchase_returns?": eq }, "purchases/payments": { "vouchers?": eq },
  "purchases/payables": { "rpc/report_ap_aging ": ids },
  "purchases/reports": { "rpc/report_purchases_summary ": ids }, "purchases/reports?group=aging": { "rpc/report_ap_aging ": ids }, "purchases/reports?group=import": { "rpc/report_import_expenses ": ids },
  "accounting/vouchers": { "vouchers?": new RegExp(`or=\\(branch_id\\.eq\\.${B},to_cash_account_id\\.in\\.\\(boxB\\)\\)`) },
  "accounting/cash": { "cash_accounts?": eq },
  "accounting/journals": { "rpc/journal_list ": new RegExp(`"branch_id":"${B}"`) },
  "inventory/transfers": { "stock_transfers?": new RegExp(`source_branch_id=in\\.\\(${B}\\)`) },
  "inventory/transfers?tab=incoming": { "stock_transfers?": new RegExp(`dest_branch_id=in\\.\\(${B}\\)`) },
  "inventory/transfers?tab=all": { "stock_transfers?": new RegExp(`or=\\(source_branch_id\\.eq\\.${B},dest_branch_id\\.eq\\.${B}\\)`) },
  "inventory/write-offs": { "stock_adjustments?": eq }, "inventory/write-offs?tab=posted": { "stock_adjustments?": eq }, "inventory/write-offs?tab=all": { "stock_adjustments?": eq },
  "inventory/counts": { "stock_counts?": eq }, "inventory/counts?tab=done": { "stock_counts?": eq },
  "inventory/issue-vouchers": { "rpc/stock_voucher_list ": new RegExp(`"branch_id":"${B}"`) }, "inventory/receipt-vouchers": { "rpc/stock_voucher_list ": new RegExp(`"branch_id":"${B}"`) },
  "inventory/opening": { "stock_openings?": new RegExp(`branch_ids=cs\\.\\{${B}\\}`) },
  "inventory/warehouses": { "warehouses?": eq },
  "inventory/slips": { "rpc/report_stock_slips ": ids }, "inventory/slips?source=pos&direction=out": { "rpc/report_stock_slips ": ids },
  "inventory/deliveries": { "rpc/report_undelivered_sales ": ids }, "inventory/deliveries?days=30": { "rpc/report_undelivered_sales ": ids },
  "inventory/receipts": { "rpc/report_unreceived_purchases ": ids }, "inventory/receipts?days=30": { "rpc/report_unreceived_purchases ": ids },
  "hr/employees": { "employees?": eq }, "hr/advances": { "rpc/report_advances ": ids }, "hr/advances?status=settled": { "rpc/report_advances ": ids },
  "hr/payroll": { "payroll_runs?": new RegExp(`or=\\(branch_id\\.eq\\.${B},branch_id\\.is\\.null\\)`) },
  "hr/attendance": { "employees?": eq },
  "hr/reports": { "rpc/report_payroll_summary ": ids }, "hr/reports?tab=advances": { "rpc/report_advances ": ids }, "hr/reports?tab=attendance": { "rpc/report_attendance ": ids }, "hr/reports?tab=leave": { "rpc/report_leave_balances ": ids },
};
/** The page's second read of the same source, whole on purpose. */
const BESIDE: Record<string, string> = { "sales/debts": "what a reminder quotes: the customer's debt in every branch",
  "sales/customers": "the cities to choose from (T009): of every customer he reads" };
/** Its own scope line and filter write the same ?branch= (R44). */
const REPORTS = ["accounting/reports", "accounting/reports/[report]", "inventory/reports", "inventory/reports/[report]"];
/** Not narrowed, and why. */
const WHOLE: Record<string, string[]> = {
  "company-wide data": ["purchases/suppliers", "purchases/suppliers/categories", "sales/customers/categories", "inventory/items", "inventory/categories", "inventory/units", "inventory/price-lists", "inventory/labels", "accounting/accounts", "accounting/taxes",
    "accounting/periods", "accounting/mappings", "accounting/opening", "hr/settings"],
  "the branch is a column of it: a year is closed for every branch": ["purchases/unallocated"],
  "cards only": ["accounting", "inventory", "hr"],
  "finds this device's till": ["pos"],
  "one account, whole": ["sales/customers/[id]/statement", "purchases/suppliers/[id]/statement"],
  "one record": ["sales/customers/[id]", "sales/invoices/[id]", "sales/quotes/[id]", "sales/returns/[id]", "sales/receipts/[id]", "sales/pos-shifts/[id]", "sales/pos-review/[id]", "purchases/invoices/[id]", "purchases/invoices/[id]/cost", "purchases/orders/[id]",
    "purchases/returns/[id]", "purchases/claims/[id]", "purchases/payments/[id]", "purchases/expenses/[id]", "purchases/suppliers/[id]", "accounting/journals/[id]", "accounting/vouchers/[id]", "inventory/items/[id]", "inventory/counts/[id]", "inventory/issue-vouchers/[id]", "inventory/receipt-vouchers/[id]",
    "inventory/opening/[id]", "inventory/transfers/[id]", "inventory/write-offs/[id]", "inventory/slips/[slip]", "inventory/slips/[slip]/print", "inventory/deliveries/[id]", "inventory/deliveries/print", "inventory/receipts/[id]", "inventory/receipts/print", "hr/advances/[id]", "hr/employees/[id]", "hr/payroll/[id]", "print/[paper]/[id]"],
  "a form (its lists are to choose from)": ["sales/new", "sales/collect", "sales/customers/new", "sales/customers/import", "sales/quotes/new", "sales/quotes/[id]/edit", "sales/invoices/[id]/return", "sales/invoices/[id]/cancel-rest", "inventory/deliveries/new", "inventory/receipts/new", "purchases/new", "purchases/invoices/new",
    "purchases/orders/new", "purchases/payments/new", "purchases/returns/new", "purchases/suppliers/new", "purchases/suppliers/import", "accounting/journals/new", "inventory/items/new", "inventory/items/import", "inventory/counts/new",
    "inventory/issue-vouchers/new", "inventory/receipt-vouchers/new", "inventory/transfers/new", "inventory/write-offs/new", "hr/advances/new", "hr/attendance/import", "hr/employees/new", "hr/employees/import"],
  settings: ["settings", "settings/approval-pin", "settings/audit", "settings/branches", "settings/company", "settings/company-profile", "settings/inventory", "settings/members", "settings/pos-pin", "settings/subscription",
    "settings/subscription/receipt/[requestId]", "settings/terminals", "settings/two-step"],
};

const pages = (fs.readdirSync(ROOT, { recursive: true }) as string[]).filter((f) => path.basename(f) === "page.tsx").map((f) => (path.dirname(f) === "." ? "" : path.dirname(f).split(path.sep).join("/"))).sort();
const pageOf = (key: string) => key.split("?")[0];

/** Runs the async parts of a page (they read), not the components that draw what was read. `seen` = every element on the way. */
async function run(node: ReactNode | Promise<ReactNode>, seen: ReactElement[]): Promise<void> {
  const n = await node;
  if (Array.isArray(n)) { for (const c of n) await run(c as ReactNode, seen); return; }
  if (!isValidElement(n)) return;
  seen.push(n);
  const { type, props } = n as ReactElement<{ children?: ReactNode; note?: ReactNode }>;
  if (typeof type === "function" && type.constructor.name === "AsyncFunction") return run((type as (p: unknown) => Promise<ReactNode>)(props), seen);
  await run(props.note, seen); // the latest expenses take their line as a prop
  return run(props.children, seen);
}
let asked: string[] = [];
async function open(key: string, branch: string | null) {
  const answer = { rows: [], totals: {}, alerts: [], branch_sales: [], sales_today: 0, profit_month: {}, low_stock_count: 0, expiring_count: 0, ranges: [], reasons: [], as_of: "2026-12-22" };
  const d = restDouble({ companies: [{ id: C, timezone: "Africa/Khartoum" }], cash_accounts: [{ id: "boxA", company_id: C, branch_id: A, name: "a", kind: "cash", currency: "SDG", is_active: true }, { id: "boxB", company_id: C, branch_id: B, name: "b", kind: "cash", currency: "SDG", is_active: true }] }, () => answer);
  at.client = { from: (t: string) => d.client.from(t), rpc: (...a: Parameters<typeof d.client.rpc>) => d.client.rpc(...a), auth: { getClaims: async () => ({ data: { claims: { sub: "me" } }, error: null }) } };
  asked = d.urls;
  const page = ((await import(/* @vite-ignore */ path.join(ROOT, pageOf(key), "page.tsx"))) as { default: (p: unknown) => ReactNode }).default;
  const seen: ReactElement[] = [];
  const query = Object.fromEntries(new URLSearchParams(key.split("?")[1] ?? ""));
  await run(page({ params: Promise.resolve({ companyId: C }), searchParams: Promise.resolve({ ...query, ...(branch ? { branch } : {}) }) }), seen);
  return seen.some((e) => e.type === BranchNote && (e.props as { scope: unknown }).scope);
}
beforeEach(() => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  at.shell = { ...sampleShell, can: new Proxy({}, { get: () => true }) };
});

describe("every page of a company has a decision about the shell's branch", () => {
  it("no page is without one, and none is decided twice or gone", () => {
    const decided = [...new Set(Object.keys(NARROWED).map(pageOf)), ...REPORTS, ...Object.values(WHOLE).flat()];
    expect(pages.filter((p) => !decided.includes(p))).toEqual([]);
    expect(decided.filter((p, i) => !pages.includes(p) || decided.indexOf(p) !== i)).toEqual([]);
  });
});

describe("a page that says it is narrowed asks for its branch", () => {
  for (const [key, asks] of Object.entries(NARROWED)) {
    it(`/${key}`, async () => {
      expect(await open(key, B), "it says so").toBe(true);
      for (const [read, how] of Object.entries(asks)) {
        const reads = asked.filter((u) => u.startsWith(read));
        expect(reads, `${read} is read`).not.toEqual([]);
        // a page with another read of the same table on purpose has one of each; any other has the branch in every one
        const kept = reads.filter((u) => how.test(u));
        expect(kept.length, reads.join("\n")).toBe(pageOf(key) in BESIDE ? reads.length - 1 : reads.length);
      }
      expect(await open(key, null), "no branch: no line").toBe(false);
      expect(asked.filter((u) => u.includes(B))).toEqual([]);
    });
  }
  it("the dashboard of a member who buys and does not sell: his latest purchases too", async () => {
    at.shell = { ...sampleShell, can: new Proxy({}, { get: (_t, k) => k !== "salesCreate" && k !== "salesPost" }) };
    await open("", B);
    expect(asked.filter((u) => u.startsWith("purchase_invoices?"))).toEqual([expect.stringMatching(eq)]);
  });
});
