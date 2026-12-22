import { cookies } from "next/headers";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { ShellSkeleton } from "@/components/ShellSkeleton";
import { RouteSkeleton } from "@/components/Loaders";
import { OwnerDashboard } from "@/features/sales/components/OwnerDashboard";
import { chartRanges, change, isTrendPeriod, monthEnd, monthsBack, periodRanges, sumRange } from "@/features/sales/trend-math";
import { currentBranchId } from "@/lib/branch/current-branch";
import { branchScope } from "@/lib/branch/list-scope";
import { MENU_FOLD_COOKIE, isMenuFolded } from "@/lib/nav/menu-fold";
import type { DashboardTrends, OwnerDashboard as Data, TrendCompared, TrendPeriod, TrendsBlock } from "@/types/sales";
import { sampleShell } from "../sample";

// The owner's dashboard with its charts, on fabricated figures (design preview only, MIZAN_DESIGN_PREVIEW=1). ?period=today|7d|month;
// ?empty=1: a company with no sales yet (the charts still stand, flat). ?loading=1: the skeleton shown while the page loads.
const TODAY = "2026-12-21";

/** A day's sales, fabricated but steady: a weekly rhythm and a slow climb, so the charts look like a shop's month. */
function sampleDay(d: string, empty: boolean): number {
  if (empty) return 0;
  const t = Date.parse(`${d}T00:00:00Z`) / 86_400_000;
  const week = [0.7, 0.9, 1, 1.05, 1.25, 1.4, 0.55][Math.floor(t) % 7];
  return Math.round((600_000 + (t % 60) * 9_000) * week / 1000) * 1000;
}

function sampleTrends(period: TrendPeriod, empty: boolean): DashboardTrends {
  const { current, previous } = periodRanges(TODAY, period);
  const chart = chartRanges(TODAY, period);
  const byDay = new Map<string, number>();
  for (let k = 0; k < 75; k++) {
    const d = new Date(Date.parse(`${TODAY}T00:00:00Z`) - k * 86_400_000).toISOString().slice(0, 10);
    byDay.set(d, sampleDay(d, empty));
  }
  const c = sumRange(byDay, current);
  const p = sumRange(byDay, previous);
  const months = [5, 4, 3, 2, 1, 0].map((n) => {
    const from = monthsBack(TODAY, n);
    const revenue = empty ? 0 : [14.1, 15.2, 13.8, 16.1, 16.4, 12.6][5 - n] * 1_000_000;
    const expense = empty ? 0 : [11.0, 11.6, 10.9, 12.3, 12.9, 10.4][5 - n] * 1_000_000;
    return { from, to: n === 0 ? TODAY : monthEnd(from), revenue, expense, net: revenue - expense };
  });
  const profitNow = empty ? 0 : 2_200_000;
  const profitPrev = empty ? 0 : 2_450_000;
  const expenseNow = empty ? 0 : 10_400_000;
  const expensePrev = empty ? 0 : 9_550_000;
  return {
    period, current, previous,
    sales: {
      current: c, previous: p, change: change(c, p),
      points: chart.days.map((d, k) => ({ day: d, prevDay: chart.previous[k], current: byDay.get(d) ?? 0, previous: chart.previous[k] ? byDay.get(chart.previous[k]!) ?? 0 : null })),
    },
    categories: empty ? [] : [
      { key: "c1", label: "مواد غذائية", net: 6_200_000 }, { key: "c2", label: "منظفات", net: 4_100_000 },
      { key: "c3", label: "مشروبات", net: 3_300_000 }, { key: "c4", label: "أدوات منزلية", net: 2_600_000 }, { key: "c5", label: "حلويات", net: 1_150_000 },
    ],
    months,
    profit: { current: profitNow, previous: profitPrev, change: change(profitNow, profitPrev) },
    expense: { current: expenseNow, previous: expensePrev, change: change(expenseNow, expensePrev, false) },
  };
}

const sampleData: Data = {
  as_of: TODAY, branch_scoped: false, sales_today: 742_000, invoices_today: 38,
  branch_sales: [
    { branch_id: sampleShell.branches[0].id, name: "الفرع الرئيسي", today: 452_000, month: 9_400_000 },
    { branch_id: sampleShell.branches[1].id, name: "فرع الخرطوم", today: 290_000, month: 5_600_000 },
  ],
  receivables: [{ currency: "SDG", balance: 4_820_000, not_due: 3_280_000, overdue: 1_540_000, customers: 14 }],
  net_profit_month: 2_200_000, profit_month: { revenue: 12_600_000, expense: 10_400_000, net_income: 2_200_000 },
  cash_balances: { total: 6_900_000, boxes: [] }, payables: 2_150_000,
  low_stock_count: 6, expiring_count: 2, alerts: [], recent: [],
};

/** ?case=: what the plain sample does not show. `late`: the trends come after the rest (`latefew`: for a member who reads the sales alone); `failed`: a report did not answer; `credit`: dollars, and customers who
 *  paid ahead; `loss`: returns and a loss, against nothing before; `big`: very large figures and long names; `cashier`, `store`: members who read little. */
const CASES = ["late", "latefew", "failed", "credit", "loss", "big", "cashier", "store"] as const;
type Case = (typeof CASES)[number];

function sampleCase(which: Case | undefined, period: TrendPeriod, empty: boolean): { data: Data; trends: TrendsBlock } {
  const load = sampleTrends(period, empty);
  const block = (l: DashboardTrends | Promise<DashboardTrends>, sales = true, profit = true): TrendsBlock => ({ period, sales, profit, load: l });
  if (empty) return { trends: block(load), data: { ...sampleData, sales_today: 0, invoices_today: 0, receivables: [], net_profit_month: 0, profit_month: { revenue: 0, expense: 0, net_income: 0 },
    cash_balances: { total: 0, boxes: [] }, payables: 0, low_stock_count: 0, expiring_count: 0, branch_sales: sampleData.branch_sales!.map((b) => ({ ...b, today: 0, month: 0 })) } };
  const late = <T,>(v: T) => new Promise<T>((done) => setTimeout(() => done(v), 3000));
  if (which === "late") return { data: sampleData, trends: block(late(load)) };
  // a cashier's, with two currencies, dollars paid ahead only
  if (which === "latefew") return { data: { ...sampleData, branch_sales: undefined, net_profit_month: undefined, profit_month: undefined, receivables: [
    ...sampleData.receivables!, { currency: "USD", balance: -120.5, not_due: 0, overdue: 0, customers: 1 }] },
    trends: block(late({ period, current: load.current, previous: load.previous, sales: load.sales, categories: load.categories }), true, false) };
  if (which === "failed") return { data: sampleData, trends: block({ period, current: load.current, previous: load.previous, sales: load.sales, failed: true }) };
  if (which === "credit") return { trends: block(load), data: { ...sampleData, receivables: [
    { currency: "SDG", balance: 4_520_000, not_due: 3_280_000, overdue: 1_540_000, customers: 14 }, { currency: "USD", balance: 1_250.5, not_due: 0, overdue: 1_250.5, customers: 2 }] } };
  if (which === "loss") {
    const s = load.sales!;
    return { data: sampleData, trends: block({ ...load, sales: { ...s, previous: 0, change: change(s.current, 0), points: s.points.map((p, k) => ({ ...p, current: k === 2 ? -240_000 : p.current, previous: p.previous === null ? null : 0 })) },
      categories: [...load.categories!.slice(0, 3), { key: "none", label: "", net: 900_000 }, { key: "c9", label: "أجهزة", net: -350_000 }],
      profit: { current: -800_000, previous: 0, change: change(-800_000, 0) }, expense: { current: 900_000, previous: 0, change: change(900_000, 0, false) } }) };
  }
  if (which === "big") {
    const x = 1_000_000;
    const big = (c: TrendCompared) => ({ current: c.current * x, previous: 0.01, change: change(c.current * x, 0.01) });
    return { data: { ...sampleData, sales_today: 742_000 * x, receivables: [{ currency: "SDG", balance: 4_820_000.55 * x, not_due: 3_280_000.5 * x, overdue: 1_540_000.05 * x, customers: 14 }],
      branch_sales: sampleData.branch_sales!.map((b, k) => ({ ...b, name: k ? "فرع السوق الشعبي بأم درمان مقابل موقف المواصلات القديم" : b.name, today: b.today * x, month: b.month * x })) },
    trends: block({ ...load, sales: { ...big(load.sales!), points: load.sales!.points.map((p) => ({ ...p, current: p.current * x, previous: p.previous === null ? null : 0.5 })) },
      categories: load.categories!.map((c, k) => ({ ...c, label: k ? c.label : "مستلزمات المطابخ والمطاعم والفنادق والمناسبات الكبيرة", net: c.net * x })),
      months: load.months!.map((m) => ({ ...m, revenue: m.revenue * x, expense: m.expense * x, net: m.net * x })), profit: big(load.profit!), expense: big(load.expense!) }) };
  }
  // the RPC leaves out what these members may not read (report_owner_dashboard, decision C)
  const few: Data = { as_of: TODAY, branch_scoped: true, low_stock_count: 6, expiring_count: 2, alerts: [] };
  if (which === "store") return { data: few, trends: block({ period, current: load.current, previous: load.previous }, false, false) };
  if (which === "cashier") return { data: { ...few, sales_today: 290_000, invoices_today: 12, branch_sales: [sampleData.branch_sales![1]], receivables: sampleData.receivables, recent: [] },
    trends: block({ period, current: load.current, previous: load.previous, sales: load.sales, categories: load.categories }, true, false) };
  return { data: sampleData, trends: block(load) };
}

export default function OwnerDashboardPreview({ searchParams }: PageProps<"/design/owner-dashboard">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const period = isTrendPeriod(sp.period) ? sp.period : "month";
  const which = CASES.find((c) => c === sp.case);
  const { data, trends } = sampleCase(which, period, sp.empty === "1");
  const branch = currentBranchId(sp, sampleShell.branches);
  const seller = which !== "store";
  const all = which !== "store" && which !== "cashier" && which !== "latefew";
  return (
    // the menu as this browser left it, as the company shell reads it (CompanyShell)
    <AppShell logos={shellLogos} data={sampleShell} folded={isMenuFolded((await cookies()).get(MENU_FOLD_COOKIE)?.value)}>
      {/* ?loading=1: the page's skeleton (its Suspense fallback), to compare its shape with the page; =shell: the company shell's */}
      {sp.loading === "1" ? <RouteSkeleton variant="dashboard" /> : sp.loading === "shell" ? <ShellSkeleton /> : (
        <OwnerDashboard companyId={sampleShell.company.id} companyName={sampleShell.company.name} data={branch ? { ...data, branch_scoped: true, branch_sales: data.branch_sales?.filter((b) => b.branch_id === branch) } : data} trends={trends}
          branch={branch} scope={branchScope(sampleShell, sp, "/design/owner-dashboard")}
          can={{ sell: seller, collect: seller, expense: all, inventory: true, salesReports: seller, incomeStatement: all }} />
      )}
    </AppShell>
  );
}
