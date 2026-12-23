import { renderToReadableStream } from "react-dom/server";
import { createTranslator } from "next-intl";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import type { DashboardTrends as Trends, OwnerDashboard, TrendsBlock } from "@/types/sales";

type Answer = { ok: true; data: unknown } | { ok: false; code: string };
const svc = vi.hoisted(() => ({ salesSummary: vi.fn(), ranges: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ useRouter: () => ({}) }));
vi.mock("@/features/sales/service", () => ({ salesService: { salesSummary: svc.salesSummary } }));
vi.mock("@/features/accounting/service", () => ({ accountingService: { incomeRanges: svc.ranges } }));

import { loadDashboardTrends } from "@/app/(app)/[companyId]/dashboard-trends";
import { DashboardTrends, hasTrends } from "../components/DashboardTrends";

const dash = { as_of: "2026-12-21", profit_month: { revenue: 900, expense: 400, net_income: 500 } };
type Range = { from: string; to: string };
/** report_income_ranges: each range asked, in order, with these figures; `restricted` = the ones that hold a cost he may not see */
const answer = (revenue: number, expense: number, restricted: (r: Range) => boolean = () => false) => async (_c: string, asked: Range[]): Promise<Answer> =>
  ({ ok: true, data: { ranges: asked.map((r) => (restricted(r) ? { ...r, restricted: true } : { ...r, revenue, expense, net_income: revenue - expense })) } });
const summary = (rows: { key: string; net: number; label?: string }[]): Answer => ({ ok: true, data: { rows: rows.map((r) => ({ label: r.key, ...r })), truncated: false } });
const ranges = () => svc.ranges.mock.calls.flatMap(([, asked]) => (asked as Range[]).map((r) => `${r.from}..${r.to}`));

beforeEach(() => {
  svc.ranges.mockReset().mockImplementation(answer(100, 60));
  svc.salesSummary.mockReset().mockImplementation(async (_c: string, group: string) => summary(group === "day"
    ? [{ key: "2026-12-01", net: 10.1 }, { key: "2026-12-21", net: 20.2 }, { key: "2026-11-21", net: 5 }, { key: "2026-11-22", net: 1000 }]
    : [{ key: "a", net: 30 }, { key: "none", net: 5, label: "" }, { key: "z", net: 0 }, { key: "back", net: -4 }]));
});

describe("what one opening reads", () => {
  it("the month: the statement the dashboard already read, the five months before and the same days of last month, each once", async () => {
    const t = await loadDashboardTrends("c", { dash, period: "month", sales: true });
    expect(ranges().sort()).toEqual(["2026-07-01..2026-07-31", "2026-08-01..2026-08-31", "2026-09-01..2026-09-30", "2026-10-01..2026-10-31", "2026-11-01..2026-11-21", "2026-11-01..2026-11-30"]);
    expect(svc.ranges).toHaveBeenCalledTimes(1);
    expect(svc.salesSummary.mock.calls.map(([, g, r]) => [g, r])).toEqual([["day", { from: "2026-11-01", to: "2026-12-21" }], ["category", { from: "2026-12-01", to: "2026-12-21" }]]);
    expect(t.profit).toMatchObject({ current: 500, previous: 40 });
    expect(t.expense).toMatchObject({ current: 400, previous: 60, change: { dir: "up", good: false } });
    expect(t.months?.at(-1)).toEqual({ from: "2026-12-01", to: "2026-12-21", revenue: 900, expense: 400, net: 500 });
    // the days after the same day of last month are not in the figure it is compared with
    expect(t.sales?.current).toBeCloseTo(30.3, 6);
    expect(t.sales?.previous).toBe(5);
    expect(t.failed).toBeUndefined();
  });
  it("no range twice: the last day of a month against the whole month before, the first of a month against its own statement", async () => {
    await loadDashboardTrends("c", { dash: { ...dash, as_of: "2027-03-31" }, period: "month", sales: false });
    expect(ranges()).toHaveLength(5);
    svc.ranges.mockClear();
    await loadDashboardTrends("c", { dash: { ...dash, as_of: "2026-12-01" }, period: "today", sales: false });
    expect(ranges().filter((r) => r === "2026-12-01..2026-12-01")).toEqual([]);
  });
  it("every read carries the branch", async () => {
    await loadDashboardTrends("c", { dash, period: "7d", sales: true, branchIds: ["b"] });
    for (const [, , f] of svc.salesSummary.mock.calls) expect(f.branchIds).toEqual(["b"]);
    expect(svc.ranges.mock.calls.map(([, , b]) => b)).toEqual([["b"]]);
    expect(ranges()).toEqual(expect.arrayContaining(["2026-12-15..2026-12-21", "2026-12-08..2026-12-14"]));
  });
  it("a member who reads neither asks for nothing", async () => {
    expect(await loadDashboardTrends("c", { dash: { as_of: "2026-12-21" }, period: "month", sales: false })).toEqual({ period: "month", current: { from: "2026-12-01", to: "2026-12-21" }, previous: { from: "2026-11-01", to: "2026-11-21" } });
    expect(svc.ranges.mock.calls.length + svc.salesSummary.mock.calls.length).toBe(0);
  });
});

describe("a read that fails leaves the rest", () => {
  it("refused for too many requests, or answered short: no months and no comparison, the sales stand, and it is said", async () => {
    for (const bad of [{ ok: false, code: "RATE_LIMITED" }, { ok: true, data: { ranges: [] } }]) {
      svc.ranges.mockResolvedValue(bad);
      const t = await loadDashboardTrends("c", { dash, period: "month", sales: true });
      expect([t.months, t.profit, t.expense, t.failed]).toEqual([undefined, undefined, undefined, true]);
      expect([!!t.sales, !!t.categories]).toEqual([true, true]);
    }
  });
  it("one month that holds costs he may not see: no six months, the comparison stands, and nothing is announced", async () => {
    svc.ranges.mockImplementation(answer(100, 60, (r) => r.from === "2026-08-01"));
    const t = await loadDashboardTrends("c", { dash, period: "month", sales: true });
    expect([t.months, t.failed, !!t.profit]).toEqual([undefined, undefined, true]);
  });
  it("costs he may not see in all of it are his permissions, not a failure", async () => {
    svc.ranges.mockImplementation(answer(100, 60, () => true));
    const t = await loadDashboardTrends("c", { dash, period: "month", sales: true });
    expect([t.months, t.profit, t.failed]).toEqual([undefined, undefined, undefined]);
  });
  it("the sales did not answer: said, and the profit stands", async () => {
    svc.salesSummary.mockResolvedValue({ ok: false, code: "UNKNOWN" });
    const t = await loadDashboardTrends("c", { dash, period: "month", sales: true });
    expect([t.sales, t.categories, t.failed, !!t.profit]).toEqual([undefined, undefined, true, true]);
  });
});

const base: OwnerDashboard = { as_of: "2026-12-21", branch_scoped: false, low_stock_count: 0, expiring_count: 0, alerts: [] };
const A = "aaaaaaaa-0000-4000-8000-000000000001", B = "bbbbbbbb-0000-4000-8000-000000000002";
async function draw(trends: Partial<Trends>, data: Partial<OwnerDashboard> = {}, branch: string | null = null) {
  const block: TrendsBlock = { period: "month", sales: true, profit: true, load: Promise.resolve({ period: "month", current: { from: "2026-12-01", to: "2026-12-21" }, previous: { from: "2026-11-01", to: "2026-11-21" }, ...trends }) };
  const stream = await renderToReadableStream(<DashboardTrends base="/c" block={block} data={{ ...base, ...data }} branch={branch} openBranches={[A]} links={{ salesReports: true, incomeStatement: true, debts: true }} />);
  await stream.allReady;
  return (await new Response(stream).text()).replaceAll("&amp;", "&").replaceAll("<!-- -->", "");
}

describe("what is drawn", () => {
  it("the figures and links are the report's: its own order, its name for no category, its returns", async () => {
    const t = await loadDashboardTrends("c", { dash, period: "month", sales: true });
    expect(t.categories).toEqual([{ key: "a", label: "a", net: 30 }, { key: "none", label: "", net: 5 }, { key: "back", label: "back", net: -4 }]);
    const html = await draw(t);
    expect(html).toContain(ar.sales.reports.noCategory);
    expect(html).toContain("/c/sales/reports?group=day&from=2026-12-01&to=2026-12-21");
    expect(html).toContain("/c/accounting/reports/income-statement?from=2026-12-01&to=2026-12-21");
  });
  it("every link keeps the branch, the debts' and the periods' too", async () => {
    const html = await draw({}, { receivables: [{ currency: "SDG", balance: 5, not_due: 5, overdue: 0, customers: 1 }] }, A);
    const hrefs = [...html.matchAll(/href="([^"]+)"/g)].map((m) => m[1]);
    expect(hrefs).toHaveLength(4);
    expect(hrefs.filter((h) => !h.includes(`branch=${A}`))).toEqual([]);
  });
  it("a stopped branch has its bar and no link: the shell cannot be narrowed to it", async () => {
    const html = await draw({}, { branch_sales: [{ branch_id: A, name: "أ", today: 1, month: 9 }, { branch_id: B, name: "ب", today: 0, month: 4 }] });
    expect(html).toContain(`branch=${A}`);
    expect(html).not.toContain(B);
    expect(html).toContain("ب");
  });
  it("debts of two currencies, and what customers paid ahead: the parts add up to the balance shown", async () => {
    const html = await draw({}, { receivables: [{ currency: "SDG", balance: 700, not_due: 600, overdue: 400, customers: 3 }, { currency: "USD", balance: 20.5, not_due: 20.5, overdue: 0, customers: 1 }] });
    expect(html).toContain("الرصيد بعد طرح 300 ج.س للعملاء عندنا");
    expect(html).toContain("20.50 $");
    expect(html.match(/الرصيد بعد طرح/g)).toHaveLength(1);
  });
  it("against a period before of zero: no arrow and no better or worse, in words too", async () => {
    const html = await draw({ profit: { current: 50, previous: 0, change: { pct: null, dir: "up", good: null } } });
    expect(html).toContain("لا مقارنة، فالفترة السابقة صفر.");
    expect(html).not.toMatch(/mz-kpi__arrow|mz-kpi__trend--(good|bad)|تراجع/);
    expect(await draw({ profit: { current: 1, previous: 0, change: { pct: null, dir: "up", good: null } }, expense: { current: 60, previous: 50, change: { pct: 20, dir: "up", good: false } } })).toContain("ارتفع +20% عن نفس الأيام من الشهر الماضي، وهذا تراجع.");
  });
  it("a shorter month before is said, and a read that failed too", async () => {
    const html = await draw({ failed: true, current: { from: "2027-03-01", to: "2027-03-31" }, previous: { from: "2027-02-01", to: "2027-02-28" }, profit: { current: 1, previous: 1, change: { pct: 0, dir: "flat", good: null } } });
    expect(html).toContain("أيامه 28 مقابل 31 هذا الشهر");
    expect(html).toContain(ar.dashboard.trends.failed);
  });
  it("a member who reads nothing of it gets no heading; one who sees debts alone does", () => {
    const block: TrendsBlock = { period: "month", sales: false, profit: false, load: {} as Trends };
    expect(hasTrends(block, base)).toBe(false);
    expect(hasTrends(block, { ...base, receivables: [{ currency: "USD", balance: 5, not_due: 0, overdue: 5, customers: 1 }] })).toBe(true);
  });
});
