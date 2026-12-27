import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import HrReports from "@/app/(app)/[companyId]/hr/reports/page";
import PurchaseReports from "@/app/(app)/[companyId]/purchases/reports/page";
import SupplierStatement from "@/app/(app)/[companyId]/purchases/suppliers/[id]/statement/page";
import CustomerStatement from "@/app/(app)/[companyId]/sales/customers/[id]/statement/page";
import SalesReports from "@/app/(app)/[companyId]/sales/reports/page";
import { sampleShell } from "@/app/design/sample";
import { at, db, reset, route } from "./paper";

// Owner's test, 27 Dec: the from/to fields send their own text (day/month/year); these pages took ISO only and dropped the rest without a word, so the
// figures were those of the default period. What the RPC is asked, what the fields and the links then hold, for a typed, a refused and a back-to-front period.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const can = { ...sampleShell.can, purchasePayment: true, suppliersManage: true, hrPayrollView: true, hrAttendance: true, hrView: true, reports: true };

beforeEach(() => {
  reset();
  at.shell = { ...sampleShell, can };
  db.tables = {
    companies: [{ id: C, name: "الشركة", timezone: "Africa/Khartoum", settings: {} }],
    customers: [{ id: D, code: "C-3", name: "العميل", currency: "SDG" }], suppliers: [{ id: D, code: "S-3", name: "المورد", currency: "SDG", is_active: true }],
  };
  const span = { from: "2026-12-01", to: "2026-12-15", rows: [], truncated: false };
  db.rpc = {
    report_sales_summary: { ...span, totals: {} }, report_item_profitability: { ...span, totals: {} }, report_purchases_summary: { ...span, totals: {} },
    report_payroll_summary: { ...span, totals: {} }, report_attendance: { ...span, totals: {} },
    customer_statement: { ...span, customer: { id: D, code: "C-3", name: "العميل", currency: "SDG" }, currency: "SDG", opening_balance: 0, closing_balance: 0, totals: { debit: 0, credit: 0 }, branch_scoped: false },
    supplier_statement: { ...span, supplier: { id: D, code: "S-3", name: "المورد", currency: "SDG" }, currency: "SDG", opening_balance: 0, closing_balance: 0, totals: { debit: 0, credit: 0 }, branch_scoped: false },
  };
});

type Case = [string, unknown, Record<string, string>, string, "args" | "filters"];
const CASES: Case[] = [
  ["sales reports", SalesReports, {}, "report_sales_summary", "filters"],
  ["the profit of the items", SalesReports, { group: "profit" }, "report_item_profitability", "filters"],
  ["purchase reports", PurchaseReports, {}, "report_purchases_summary", "filters"],
  ["the payrolls", HrReports, { tab: "payroll" }, "report_payroll_summary", "filters"],
  ["attendance", HrReports, { tab: "attendance" }, "report_attendance", "filters"],
  ["a customer's statement", CustomerStatement, {}, "customer_statement", "args"],
  ["a supplier's statement", SupplierStatement, {}, "supplier_statement", "args"],
];
const draw = (Page: unknown, query: Record<string, string>) => route(Page, { companyId: C, id: D }, query);
const asked = (rpc: string, where: "args" | "filters") => db.asked.filter((c) => c.name === rpc).map((c) => {
  const a = (where === "args" ? c.args : c.args.p_filters) as Record<string, unknown>;
  return where === "args" ? [a.p_from, a.p_to] : [a.from, a.to];
});
const field = (html: string, name: "from" | "to") => new RegExp(`<input[^>]*name="${name}"[^>]*type="text"[^>]*>|<input[^>]*type="text"[^>]*name="${name}"[^>]*>`).exec(html)?.[0].match(/value="([^"]*)"/)?.[1];
const links = (html: string) => [...html.matchAll(/href="([^"]*[?&](?:amp;)?from=[^"]*)"/g)].map((m) => m[1].replaceAll("&amp;", "&"));

describe.each(CASES)("%s: the period typed in the page", (_n, Page, q, rpc, where) => {
  it("is what the RPC is asked, in either digits; the fields show it again and every link carries its ISO days", async () => {
    for (const [from, to] of [["01/12/2026", "15/12/2026"], ["٠١/١٢/٢٠٢٦", "۱۵/۱۲/۲۰۲۶"], ["2026-12-01", "2026-12-15"]]) {
      db.asked = [];
      const { html, errors } = await draw(Page, { ...q, from, to });
      expect(errors).toEqual([]);
      expect(asked(rpc, where)).toEqual([["2026-12-01", "2026-12-15"]]);
      expect([field(html, "from"), field(html, "to")]).toEqual(["01/12/2026", "15/12/2026"]);
      for (const href of links(html)) expect(href).toContain("from=2026-12-01&to=2026-12-15");
      expect(html).not.toContain("قيمة غير صالحة");
    }
  });
  it("that is not a date is said at its field, kept as typed, and nothing is read, exported or printed", async () => {
    const { html, errors } = await draw(Page, { ...q, from: "31/02/2026", to: "15/12/2026" });
    expect(errors).toEqual([]);
    expect(asked(rpc, where)).toEqual([]);
    expect([field(html, "from"), field(html, "to")]).toEqual(["31/02/2026", "15/12/2026"]);
    expect(html).toContain("قيمة غير صالحة — صحّحها أو امسحها");
    expect(html).not.toContain("/export/");
    expect(html).not.toContain("mz-pd-report");
  });
  it("that starts after it ends is said as on the inventory reports, and nothing is read", async () => {
    const { html, errors } = await draw(Page, { ...q, from: "16/12/2026", to: "15/12/2026" });
    expect(errors).toEqual([]);
    expect(asked(rpc, where)).toEqual([]);
    expect([field(html, "from"), field(html, "to")]).toEqual(["16/12/2026", "15/12/2026"]);
    expect(html).toContain("تاريخ البداية بعد تاريخ النهاية — صحّح الفترة");
    expect(html).not.toContain("/export/");
    expect(html).not.toContain("mz-pd-report");
  });
});

it("a start after today with no end reaches the database, which alone can refuse it, and the refusal is shown", async () => {
  db.rpc.report_sales_summary = new Error("VALIDATION_FAILED");
  const { errors } = await draw(SalesReports, { from: "01/01/2099" });
  expect(errors).toEqual([]);
  expect(asked("report_sales_summary", "filters")).toEqual([["2099-01-01", undefined]]);
});

it("a tab that has no period is not held back by a bad one", async () => {
  db.rpc.report_ap_aging = { rows: [], totals: [], truncated: false, branch_scoped: false };
  const { html } = await draw(PurchaseReports, { group: "aging", from: "x" });
  expect(db.asked.map((c) => c.name)).toContain("report_ap_aging");
  expect(html).not.toContain("قيمة غير صالحة");
});
