import { createTranslator } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import type { ItemProfitability } from "@/types/sales";
import { profitTable } from "../export";

// Item profitability with a cost that came after the sale (T013 PR 5c): the line under the cost, and the file's column, only when there is one.
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
import { SalesReports } from "../components/SalesReports";
const row = (o: object) => ({ key: "a", code: "A", label: "صنف أ", qty: 5, sales: 1000, cost: 500, margin: 500, margin_pct: 50, ...o });
const report = (late?: number): ItemProfitability => ({ from: "2026-12-01", to: "2026-12-31", truncated: false, rows: [row(late ? { cost: 550, margin: 450, margin_pct: 45, late_cost: late } : {}), row({ key: "b", code: "B" })], totals: { sales: 2000, cost: late ? 1050 : 1000, margin: late ? 950 : 1000, margin_pct: 47.5, ...(late ? { late_cost: late } : {}) } });
const page = async (p: ItemProfitability) => renderToStaticMarkup(<>{await SalesReports({ base: "/x", active: "profit", query: "", summary: null, profit: p, profitAllowed: true })}</>).replace(/<[^>]*>/g, " ").replace(/\s+/g, " ");
const t = createTranslator({ locale: "ar", messages: ar, namespace: "sales.reports" }) as never;
it("the page says it under the item's cost and under the total, and nothing when there is none", async () => {
  expect((await page(report(50))).match(/منها 50 ج\.س سُجّلت بعد خروج البضاعة/g)?.length).toBeGreaterThanOrEqual(2);
  expect(await page(report())).not.toContain("سُجّلت بعد خروج البضاعة");
});
it("the file has the column only when some item has it", () => {
  expect(profitTable(report(50), { reports: t }, true)).toEqual({ header: ["البند", "الكمية", "المبيعات", "التكلفة", "منها تكلفة متأخرة", "الربح", "نسبة الربح"], rows: [["صنف أ (A)", 5, 1000, 550, 50, 450, 45], ["صنف أ (B)", 5, 1000, 500, null, 500, 50], ["المجموع", null, 2000, 1050, 50, 950, 47.5]] });
  expect(profitTable(report(), { reports: t }, true).header).toHaveLength(6);
  expect(profitTable(report(50), { reports: t }, false).header).toHaveLength(3);
});
