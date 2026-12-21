import "server-only";
import { accountingService } from "@/features/accounting/service";
import { salesService } from "@/features/sales/service";
import { chartRanges, change, monthEnd, monthsBack, periodRanges, sumRange } from "@/features/sales/trend-math";
import type { DashboardTrends, DayRange, TrendPeriod } from "@/types/sales";

/**
 * The dashboard's trends, read from reports that already exist (no RPC of its own): report_sales_summary by day and by category, and
 * report_income_statement per month. Each block is absent when the member may not read it or the read failed: the dashboard then draws
 * nothing for it, as it does for the blocks report_owner_dashboard leaves out.
 */
export type { DashboardTrends };

type Totals = { totals?: { revenue?: number | string; expense?: number | string; net_income?: number | string } };
const num = (v: number | string | undefined | null) => (v === undefined || v === null ? 0 : Number(v));

export async function loadDashboardTrends(companyId: string, i: {
  /** the company's today (report_owner_dashboard's as_of) */
  today: string;
  period: TrendPeriod;
  branchIds?: string[];
  /** the member reads the sales reports (sales.invoice.post or reports.profit.view, as the reports page) */
  sales: boolean;
  /** the member reads the income statement (reports.profit.view): the dashboard returned the month's profit */
  profit: boolean;
}): Promise<DashboardTrends> {
  const { current, previous } = periodRanges(i.today, i.period);
  const chart = chartRanges(i.today, i.period);
  const branch = i.branchIds?.length ? { branchIds: i.branchIds } : {};

  const firstPrev = chart.previous.find((d) => d !== null) ?? previous.from;
  const dayFrom = [firstPrev, previous.from, chart.days[0]].sort()[0];

  const statement = async (r: DayRange) => {
    const res = await accountingService.report("income-statement", companyId, { from: r.from, to: r.to, ...branch });
    if (!res.ok) return null;
    const t = (res.data as Totals | null)?.totals;
    return t ? { revenue: num(t.revenue), expense: num(t.expense), net: num(t.net_income) } : null;
  };
  // six months to this month so far; the period's own comparison is read apart when it is not one of them
  const monthRanges = [5, 4, 3, 2, 1, 0].map((n) => {
    const from = monthsBack(i.today, n);
    return { from, to: n === 0 ? i.today : monthEnd(from) };
  });

  const [days, cats, months, cur, prev] = await Promise.all([
    i.sales ? salesService.salesSummary(companyId, "day", { from: dayFrom, to: i.today, ...branch }) : null,
    i.sales ? salesService.salesSummary(companyId, "category", { ...current, ...branch }) : null,
    i.profit ? Promise.all(monthRanges.map(statement)) : null,
    i.profit && i.period !== "month" ? statement(current) : null,
    i.profit ? statement(previous) : null,
  ]);

  const out: DashboardTrends = { period: i.period, current, previous };

  if (days?.ok && !days.data.truncated) {
    const byDay = new Map(days.data.rows.map((r) => [r.key.slice(0, 10), num(r.net)]));
    const c = sumRange(byDay, current);
    const p = sumRange(byDay, previous);
    out.sales = {
      current: c, previous: p, change: change(c, p),
      points: chart.days.map((d, k) => {
        const pd = chart.previous[k];
        return { day: d, prevDay: pd, current: byDay.get(d) ?? 0, previous: pd ? byDay.get(pd) ?? 0 : null };
      }),
    };
  }
  if (cats?.ok) {
    out.categories = cats.data.rows.filter((r) => num(r.net) > 0).slice(0, 5).map((r) => ({ key: r.key, label: r.label, net: num(r.net) }));
  }
  if (months && months.every((m) => m !== null)) {
    out.months = months.map((m, k) => ({ ...monthRanges[k], revenue: m!.revenue, expense: m!.expense }));
  }
  const now = i.period === "month" ? months?.[5] ?? null : cur;
  if (now && prev) {
    out.profit = { current: now.net, previous: prev.net, change: change(now.net, prev.net) };
    out.expense = { current: now.expense, previous: prev.expense, change: change(now.expense, prev.expense, false) };
  }
  return out;
}
