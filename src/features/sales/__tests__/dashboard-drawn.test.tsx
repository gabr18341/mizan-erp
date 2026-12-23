import { createTranslator } from "next-intl";
import { renderToReadableStream, renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import type { PairDatum, TrendDatum } from "@/components/ui/charts-model";
import type { OwnerDashboard } from "@/types/sales";

// The whole of the trends as the page draws them, from the page down: every answer of a report is a number that no other question gets, so a
// figure, a line, a bar or a link that comes from another day, month, branch or side shows another number than the one written here.
type Range = readonly [string, string];
type F = { from: string; to: string; branchIds?: string[] };
type Card = { label: string; value: string; href?: string; testId?: string; spark?: number[]; trend?: { text: string; dir: string; good: boolean | null } };
const at = vi.hoisted(() => ({ dash: null as unknown, shell: null as unknown, asked: [] as string[], cards: [] as unknown[], sales: null as unknown, pairs: null as unknown }));
const [A, B, STOPPED] = ["aaaaaaaa-0000-4000-8000-000000000001", "bbbbbbbb-0000-4000-8000-000000000002", "cccccccc-0000-4000-8000-000000000003"];

const dayNo = (d: string) => Date.parse(`${d}T00:00:00Z`) / 86_400_000 - 20_000;
/** a day's sales: 100 pounds a day later, and the day itself in the piastres */
const sold = (d: string) => dayNo(d) * 100 + Number(d.slice(8)) / 100;
const days = (from: string, to: string) => Array.from({ length: dayNo(to) - dayNo(from) + 1 }, (_, i) => new Date((dayNo(from) + 20_000 + i) * 86_400_000).toISOString().slice(0, 10));
/** a range's statement: both its ends are in both figures */
const stated = (from: string, to: string) => { const revenue = dayNo(to) * 10_000 + dayNo(from), expense = dayNo(from) * 3_000 + dayNo(to) * 2; return { revenue, expense, net_income: revenue - expense }; };
const inCategories = (from: string, to: string) => [["food", "غذائية", 7], ["none", "", 3], ["back", "أجهزة", -1]].map(([key, label, k]) => ({ key, label, net: (k as number) * (dayNo(from) * 1000 + dayNo(to)) }));

vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useTranslations: (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => at.shell }));
vi.mock("@/features/platform/service", () => ({ platformService: { companyProfileNotice: async () => false } }));
vi.mock("@/features/purchases/service", () => ({ purchasesService: { invoices: async () => [] } }));
vi.mock("@/features/sales/service", () => ({ salesService: {
  dashboard: async () => at.dash,
  salesSummary: async (_c: string, group: string, f: F) => {
    at.asked.push(`${group} ${f.from}..${f.to}`);
    return { ok: true, data: { truncated: false, rows: group === "day" ? days(f.from, f.to).map((d) => ({ key: d, label: d, net: sold(d) })) : inCategories(f.from, f.to) } };
  },
} }));
vi.mock("@/features/accounting/service", () => ({ accountingService: { incomeRanges: async (_c: string, asked: F[]) => ({ ok: true, data: { ranges: asked.map((f) => { at.asked.push(`statement ${f.from}..${f.to}`); return { from: f.from, to: f.to, ...stated(f.from, f.to) }; }) } }) } }));
vi.mock("@/components/ui/Charts", () => ({ TrendChart: (p: unknown) => { at.sales = p; return null; }, PairChart: (p: unknown) => { at.pairs = p; return null; } }));
vi.mock("@/components/ui/KpiCard", async (real) => { const m = await real<typeof import("@/components/ui/KpiCard")>(); return { ...m, KpiCard: (p: Card) => { at.cards.push(p); return m.KpiCard(p as never); } }; });

import { sampleShell } from "@/app/design/sample";
import DashboardPage from "@/app/(app)/[companyId]/page";
import { money } from "../components/format";

const full: OwnerDashboard = {
  as_of: "2026-12-21", branch_scoped: false, low_stock_count: 0, expiring_count: 0, alerts: [], recent: [], sales_today: 11, invoices_today: 1,
  branch_sales: [{ branch_id: A, name: "أ", today: 25, month: 400 }, { branch_id: B, name: "ب", today: 50, month: 100 }, { branch_id: STOPPED, name: "ج", today: 0, month: 0 }],
  net_profit_month: stated("2026-12-01", "2026-12-21").net_income, profit_month: stated("2026-12-01", "2026-12-21"),
  receivables: [{ currency: "SDG", balance: 700, not_due: 750, overdue: 250, customers: 3 }, { currency: "USD", balance: -120.5, not_due: 0, overdue: 0, customers: 1 }],
};
async function draw(query: Record<string, string> = {}, can: Record<string, boolean> = {}) {
  at.shell = { ...sampleShell, branches: [A, B, STOPPED].map((id, i) => ({ id, code: `${i}`, nameAr: `${i}`, nameEn: null, isActive: id !== STOPPED })), can: { ...sampleShell.can, ...can } };
  const stream = await renderToReadableStream(DashboardPage({ params: Promise.resolve({ companyId: "c" }), searchParams: Promise.resolve(query) } as never));
  await stream.allReady;
  return (await new Response(stream).text()).replaceAll("&amp;", "&").replaceAll("<!-- -->", "");
}
const figure = (html: string, id: string) => new RegExp(`data-testid="${id}".*?</figure>`).exec(html)?.[0] ?? "";
const hrefs = (html: string) => [...html.matchAll(/href="([^"]+)"/g)].map((m) => m[1]);
const cells = (html: string) => [...html.matchAll(/<tr>(.*?)<\/tr>/g)].map((r) => [...r[1].matchAll(/<t[hd][^>]*>(.*?)<\/t[hd]>/g)].map((c) => c[1].replace(/<[^>]+>/g, "")));
const bars = (html: string) => [...html.matchAll(/__label"><bdi>(.*?)<\/bdi>.*?inline-size:([\d.]+)%.*?__value"><bdi dir="ltr">(.*?)<\/bdi>/g)].map((m) => [m[1], Number(m[2]), m[3]]);
const card = (id: string) => (at.cards as Card[]).find((c) => c.testId === id)!;
const pct = (now: number, was: number) => Math.round(((now - was) / Math.abs(was)) * 1000) / 10;
const sum = (from: string, to: string) => Math.round(days(from, to).reduce((s, d) => s + sold(d) * 100, 0)) / 100;

beforeEach(() => { at.dash = full; at.asked = []; at.cards = []; at.sales = at.pairs = null; });

const SALES = "/c/sales/reports?group=", IS = "/c/accounting/reports/income-statement?";
const MONTHS: Range[] = [["2026-07-01", "2026-07-31"], ["2026-08-01", "2026-08-31"], ["2026-09-01", "2026-09-30"], ["2026-10-01", "2026-10-31"], ["2026-11-01", "2026-11-30"], ["2026-12-01", "2026-12-21"]];

describe.each<{ period: "month" | "7d" | "today"; now: Range; before: Range; drawn: Range; against: string }>([
  { period: "month", now: ["2026-12-01", "2026-12-21"], before: ["2026-11-01", "2026-11-21"], drawn: ["2026-12-01", "2026-12-21"], against: "2026-11-01" },
  { period: "7d", now: ["2026-12-15", "2026-12-21"], before: ["2026-12-08", "2026-12-14"], drawn: ["2026-12-15", "2026-12-21"], against: "2026-12-08" },
  { period: "today", now: ["2026-12-21", "2026-12-21"], before: ["2026-12-20", "2026-12-20"], drawn: ["2026-12-15", "2026-12-21"], against: "2026-12-08" },
])("$period: every figure and link", ({ period, now, before, drawn, against }) => {
  it("the three cards, their lines and their reports", async () => {
    await draw({ period });
    const [n, b] = [stated(...now), stated(...before)];
    const range = `from=${now[0]}&to=${now[1]}`;
    expect(card("trend-sales")).toMatchObject({ value: money(sum(...now)), href: `${SALES}day&${range}`, spark: days(...drawn).map(sold) });
    expect(card("trend-profit")).toMatchObject({ value: money(n.net_income), href: `${IS}${range}`, spark: MONTHS.map((m) => stated(...m).net_income) });
    expect(card("trend-expense")).toMatchObject({ value: money(n.expense), href: `${IS}${range}`, spark: MONTHS.map((m) => stated(...m).expense) });
    for (const [id, x, y, better] of [["trend-sales", sum(...now), sum(...before), 1], ["trend-profit", n.net_income, b.net_income, 1], ["trend-expense", n.expense, b.expense, -1]] as const) {
      const p = pct(x, y);
      expect(card(id).trend, id).toMatchObject({ text: `${p > 0 ? "+" : ""}${p.toLocaleString("en")}%`, dir: p === 0 ? "flat" : p > 0 ? "up" : "down", good: p === 0 ? null : p * better > 0 });
    }
  });
  it("each day, the day it is compared with, its click and its row for a screen reader", async () => {
    const html = figure(await draw({ period }), "chart-sales");
    const day = days(...drawn), was = days(against, "2026-12-14").slice(0, day.length);
    const points = (at.sales as { data: TrendDatum[] }).data;
    expect(points.map((p) => [p.current, p.previous, p.currentText, p.previousText, p.href])).toEqual(day.map((d, i) => [sold(d), sold(was[i]), money(sold(d)), money(sold(was[i])), `${SALES}day&from=${d}&to=${d}`]));
    expect(cells(html).slice(1).map((r) => r.slice(1))).toEqual(day.map((d, i) => [money(sold(d)), money(sold(was[i]))]));
    expect(cells(html)[0].slice(1)).toEqual([ar.dashboard.trends.seriesNow[period], ar.dashboard.trends.seriesPrev[period]]);
    expect(hrefs(html)).toEqual([`${SALES}day&from=${drawn[0]}&to=${drawn[1]}`]);
    expect(html).toContain(money(sold("2026-12-21"))); // the best day is the last: each sells more than the one before
  });
  it("six months: revenue and expense each on its side, the profit, and the report of the month pressed", async () => {
    const html = figure(await draw({ period }), "chart-pl");
    const s = MONTHS.map((m) => stated(...m));
    expect((at.pairs as { data: PairDatum[] }).data.map((p) => [p.first, p.second, p.firstText, p.secondText, p.note, p.href])).toEqual(MONTHS.map(([from, to], i) =>
      [s[i].revenue, s[i].expense, money(s[i].revenue), money(s[i].expense), `الربح ${money(s[i].net_income)}`, `${IS}from=${from}&to=${to}`]));
    expect((at.pairs as { labels: object }).labels).toMatchObject({ first: "إيراد", second: "مصروف" });
    expect(cells(html)).toEqual([["الشهر", "إيراد", "مصروف"], ...s.map((x) => [expect.any(String), money(x.revenue), money(x.expense)])]);
    expect(hrefs(html)).toEqual([`${IS}from=2026-07-01&to=2026-12-21`]);
  });
  it("the categories of the period, and their report over the same days", async () => {
    const html = figure(await draw({ period }), "chart-categories");
    const [food, none, back] = inCategories(...now);
    expect(bars(html)).toEqual([["غذائية", 100, money(food.net)], [ar.sales.reports.noCategory, expect.closeTo(300 / 7, 6), money(none.net)], ["أجهزة", 0, money(back.net)]]);
    expect(hrefs(html)).toEqual(Array(4).fill(`${SALES}category&from=${now[0]}&to=${now[1]}`));
  });
  it("the branches: today's under «today», the month's otherwise, the largest first, each its own report over those days", async () => {
    const html = figure(await draw({ period }), "chart-branches");
    const link = (id: string) => `${SALES}day&from=${period === "today" ? "2026-12-21" : "2026-12-01"}&to=2026-12-21&branch=${id}`;
    expect(html).toContain(period === "today" ? ar.dashboard.trends.branchesToday : ar.dashboard.trends.branchesMonth);
    expect(bars(html)).toEqual(period === "today" ? [["ب", 100, money(50)], ["أ", 50, money(25)], ["ج", 0, money(0)]] : [["أ", 100, money(400)], ["ب", 25, money(100)], ["ج", 0, money(0)]]);
    expect(hrefs(html)).toEqual(period === "today" ? [link(B), link(A)] : [link(A), link(B)]);
  });
});

it("the debts: each currency's balance, its parts at their shares, and what customers paid ahead, alone too", async () => {
  const html = figure(await draw(), "chart-debts");
  expect([...html.matchAll(/mz-dash-figure"><bdi dir="ltr">(.*?)<\/bdi>/g)].map((m) => m[1])).toEqual([money(700), money(-120.5, "USD")]);
  expect([...html.matchAll(/mz-chart-split__([ab])" style="inline-size:([\d.]+%)"/g)].map((m) => [m[1], m[2]])).toEqual([["a", "75%"], ["b", "25%"], ["a", "0%"], ["b", "0%"]]);
  expect(html).toContain(`غير مستحق ${money(750)}`);
  expect(html).toContain(`متأخر ${money(250)}`);
  expect([...html.matchAll(/الرصيد بعد طرح (.*?) للعملاء عندنا/g)].map((m) => m[1])).toEqual([money(300), money(120.5, "USD")]);
  expect(hrefs(html)).toEqual(["/c/sales/debts"]);
});

describe("what the eye reads: the arrow, its colour, the overdue amount and the pointed day's percentage", () => {
  const UP = "M6 1.5l5 7.5H1z", DOWN = "M6 10.5L1 3h10z";
  /** the change as a card draws it: its colour class and its arrow's path */
  const drawnTrend = (html: string, id: string) => {
    const [, colour, inside] = new RegExp(`data-testid="${id}".*?class="mz-kpi__trend mz-kpi__trend--(\\w+)">(.*?)<span class="mz-sr">`).exec(html)!;
    return { colour, arrow: /<path d="([^"]+)"/.exec(inside)?.[1] };
  };
  const draws = async (o: { dir: "up" | "down" | "flat"; good: boolean | null }) => {
    const { KpiCard } = await import("@/components/ui/KpiCard");
    return drawnTrend(renderToStaticMarkup(KpiCard({ label: "ل", value: "1", testId: "x", trend: { ...o, text: "+1%", vs: "", sr: "" } })), "x");
  };
  it("the arrow points where the figure went; green is an improvement and orange a decline, whichever way it points", async () => {
    expect(await draws({ dir: "up", good: true })).toMatchObject({ arrow: UP, colour: "good" });
    expect(await draws({ dir: "up", good: false })).toMatchObject({ arrow: UP, colour: "bad" });
    expect(await draws({ dir: "down", good: false })).toMatchObject({ arrow: DOWN, colour: "bad" });
    expect(await draws({ dir: "down", good: true })).toMatchObject({ arrow: DOWN, colour: "good" });
    expect(await draws({ dir: "flat", good: null })).toMatchObject({ arrow: undefined, colour: "flat" });
  });
  it("on the page: more sales are green and up, more expenses orange and up", async () => {
    const html = await draw();
    expect(drawnTrend(html, "trend-sales")).toMatchObject({ arrow: UP, colour: "good" });
    expect(drawnTrend(html, "trend-expense")).toMatchObject({ arrow: UP, colour: "bad" });
  });
  it("the overdue amount is written on the page, not only in the bar's spoken label", async () => {
    const shown = [...figure(await draw(), "chart-debts").matchAll(/<li>(.*?)<\/li>/g)].map((m) => m[1].replace(/<[^>]+>/g, ""));
    expect(shown).toEqual([`غير مستحق ${money(750)}`, `متأخر ${money(250)}`, `غير مستحق ${money(0, "USD")}`, `متأخر ${money(0, "USD")}`]);
  });
  it("the pointed day: its change in percent against the day it stands beside, with its arrow and colour", async () => {
    await draw({ period: "7d" });
    const [point] = (at.sales as { data: TrendDatum[] }).data;
    const p = pct(sold("2026-12-15"), sold("2026-12-08"));
    expect(p).toBeGreaterThan(0);
    expect(point).toMatchObject({ changeText: `▲ +${p.toLocaleString("en")}%`, changeGood: true });
    const { TrendTip } = await vi.importActual<typeof import("@/components/ui/charts-impl")>("@/components/ui/charts-impl");
    const tip = (d: TrendDatum) => renderToStaticMarkup(<TrendTip active payload={[{ payload: d }]} labels={{ first: "", second: "السابق", aria: "" }} />);
    expect(tip(point)).toContain(`<span class="mz-chart-tip__good"><bdi dir="ltr">▲ +${p.toLocaleString("en")}%</bdi></span>`);
    expect(tip({ ...point, changeText: "▼ -5%", changeGood: false })).toContain('<span class="mz-chart-tip__bad"><bdi dir="ltr">▼ -5%</bdi></span>');
  });
});

describe("what is asked for, and drawn, for a member without a right", () => {
  const STATEMENTS = ["statement 2026-07-01..2026-07-31", "statement 2026-08-01..2026-08-31", "statement 2026-09-01..2026-09-30", "statement 2026-10-01..2026-10-31", "statement 2026-11-01..2026-11-21", "statement 2026-11-01..2026-11-30"];
  const SUMMARIES = ["category 2026-12-01..2026-12-21", "day 2026-11-01..2026-12-21"];
  const without = (...keys: (keyof OwnerDashboard)[]) => Object.fromEntries(Object.entries(full).filter(([k]) => !keys.includes(k as never)));
  const profitKeys = ["net_profit_month", "profit_month"] as const;
  it("the owner: two summaries and six statements, none twice; the other tabs seven", async () => {
    await draw();
    expect([...at.asked].sort()).toEqual([...SUMMARIES, ...STATEMENTS]);
    for (const period of ["7d", "today"]) {
      at.asked = [];
      await draw({ period });
      expect([at.asked.length, new Set(at.asked).size]).toEqual([9, 9]);
    }
  });
  it("a seller who prepares and does not post reads no sales report, though the dashboard gives him today's sales", async () => {
    at.dash = without(...profitKeys);
    const html = await draw({}, { salesPost: false, reports: false });
    expect(at.asked).toEqual([]);
    expect(html).not.toMatch(/trend-sales|trend-profit|chart-sales|chart-pl|chart-categories|sales\/reports/);
  });
  it("one who posts and does not read profit: the sales alone, no statement and no link to it", async () => {
    at.dash = without(...profitKeys);
    const html = await draw({}, { reports: false });
    expect([...at.asked].sort()).toEqual(SUMMARIES);
    expect(html).toContain('data-testid="trend-sales"');
    expect(html).not.toMatch(/trend-profit|trend-expense|chart-pl|income-statement/);
  });
  it("one the dashboard gave no sales: no summary", async () => {
    at.dash = without("sales_today", "invoices_today", "branch_sales", "recent");
    await draw();
    expect([...at.asked].sort()).toEqual(STATEMENTS);
  });
});
