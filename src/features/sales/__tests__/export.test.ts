import { describe, expect, it } from "vitest";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { loose } from "@/lib/export/route";
import { arAgingTable, statementTable, summaryTable } from "../export";
import type { ArAging, CustomerStatement, SalesSummary } from "@/types/sales";

const tr = (locale: "ar" | "en", ns: string) => loose(createTranslator({ locale, messages: locale === "ar" ? ar : en, namespace: ns as never }) as never);
const words = (locale: "ar" | "en") => ({ reports: tr(locale, "sales.reports"), methods: tr(locale, "sales.methods"), debts: tr(locale, "sales.debts"), exports: tr(locale, "exports"), statement: tr(locale, "sales.statement") });

const summary: SalesSummary = { from: "2026-12-01", to: "2026-12-02", group_by: "payment_method", truncated: false,
  rows: [{ key: "cash", label: "cash", invoices: 1, sales: 10, returns: 0, net: 10 }], totals: { invoices: 1, sales: 10, returns: 0, net: 10 } };

describe("the headers follow the page's language, from the page's own keys", () => {
  it("Arabic and English summary, with a payment method named as the page names it", () => {
    const a = summaryTable("payment_method", summary, words("ar"));
    const e = summaryTable("payment_method", summary, words("en"));
    expect(a.header[0]).toBe(ar.sales.reports.group.payment_method);
    expect(e.header[0]).toBe(en.sales.reports.group.payment_method);
    expect(a.rows[0][0]).toBe(ar.sales.methods.cash);
    expect(e.rows[0][0]).toBe(en.sales.methods.cash);
    expect(e.header).not.toEqual(a.header);
  });
  it("no header or cell is a missing-key path", () => {
    const st: CustomerStatement = { customer: { id: "c", code: "1", name: "n", currency: "SDG" }, from: null, to: "2026-12-02", currency: "SDG", opening_balance: 0,
      rows: [{ entry_id: "e", number: "N", entry_date: "2026-12-01T10:00:00Z", line_no: 1, source_type: "something_new", description: null, memo: null, debit: 1, credit: 0, balance: 1 }],
      totals: { debit: 1, credit: 0 }, closing_balance: 1, truncated: false, branch_scoped: false };
    const aging: ArAging = { as_of: "2026-12-02", branch_scoped: false, truncated: false, totals: [], rows: [] };
    for (const locale of ["ar", "en"] as const) {
      const all = [statementTable(st, words(locale)), arAgingTable(aging, words(locale)), summaryTable("day", { ...summary, group_by: "day" }, words(locale))];
      for (const t of all) for (const cell of [...t.header, ...t.rows.flat()]) if (typeof cell === "string") expect(cell).not.toMatch(/^(sales|exports|purchases)\./);
    }
  });
  it("an unknown source is the page's «other», and a timestamp becomes its ISO day", () => {
    const st: CustomerStatement = { customer: { id: "c", code: "1", name: "n", currency: "SDG" }, from: null, to: "2026-12-02", currency: "SDG", opening_balance: 0,
      rows: [{ entry_id: "e", number: "N", entry_date: "2026-12-01T10:00:00Z", line_no: 1, source_type: "something_new", description: null, memo: null, debit: 1, credit: 0, balance: 1 }],
      totals: { debit: 1, credit: 0 }, closing_balance: 1, truncated: false, branch_scoped: false };
    const t = statementTable(st, words("ar"));
    expect(t.rows[1][0]).toBe("2026-12-01");
    expect(t.rows[1][1]).toBe(`${ar.sales.statement.source.other} N`);
  });
});
