import "server-only";
import { accountingService } from "@/features/accounting/service";
import { salesService } from "@/features/sales/service";
import { chartRanges, change, monthEnd, monthsBack, periodRanges, sumRange } from "@/features/sales/trend-math";
import type { DashboardTrends, DayRange, OwnerDashboard, TrendPeriod } from "@/types/sales";

/**
 * The dashboard's trends, read from the reports: report_sales_summary by day and by category, and the income statement's totals of the six
 * months and of the period with the one before it (report_income_ranges). Each block is absent when the member may not read it (the dashboard then draws nothing for it, as it does
 * for the blocks report_owner_dashboard leaves out) or when its read failed (`failed`: the dashboard says so).
 *
 * report_income_ranges reads every period in one call, of an allowance of its own: an opening here costs the income statement's page nothing.
 * The month so far is the statement report_owner_dashboard has already read (the same figure on both), and no range is asked for twice.
 */
type Statement = { revenue: number; expense: number; net: number };
const num = (v: number | string | undefined | null) => (v === undefined || v === null ? 0 : Number(v));

export async function loadDashboardTrends(companyId: string, i: {
  /** report_owner_dashboard's answer: the company's today, and the month's statement (absent for a member who may not read it) */
  dash: Pick<OwnerDashboard, "as_of" | "profit_month">;
  period: TrendPeriod;
  branchIds?: string[];
  /** the member reads the sales reports (sales.invoice.post or reports.profit.view, as the reports page) */
  sales: boolean;
}): Promise<DashboardTrends> {
  const today = i.dash.as_of.slice(0, 10);
  const { current, previous } = periodRanges(today, i.period);
  const chart = chartRanges(today, i.period);
  const branch = i.branchIds?.length ? { branchIds: i.branchIds } : {};
  let failed = false;
  // a refusal is the member's permissions (a month that holds costs he may not see, say): nothing to announce
  const unread = (code: string) => { if (code !== "INSUFFICIENT_PERMISSION") failed = true; return null; };

  const firstPrev = chart.previous.find((d) => d !== null) ?? previous.from;
  const dayFrom = [firstPrev, previous.from, chart.days[0]].sort()[0];

  // six months to this month so far
  const monthRanges = [5, 4, 3, 2, 1, 0].map((n) => {
    const from = monthsBack(today, n);
    return { from, to: n === 0 ? today : monthEnd(from) };
  });
  // every period of the income statement in one call, each once; the month so far is known
  const profit = i.dash.profit_month;
  const key = (r: DayRange) => `${r.from}..${r.to}`;
  const statements = async (): Promise<Map<string, Statement>> => {
    const read = new Map<string, Statement>([[key(monthRanges[5]), { revenue: num(profit!.revenue), expense: num(profit!.expense), net: num(profit!.net_income) }]]);
    const ask = [...new Map([...monthRanges, current, previous].filter((r) => !read.has(key(r))).map((r) => [key(r), { from: r.from, to: r.to }])).values()];
    const res = await accountingService.incomeRanges(companyId, ask, i.branchIds);
    if (!res.ok) unread(res.code);
    else if (res.data.ranges.length !== ask.length) unread("UNKNOWN");
    // a restricted one holds costs he may not see: his permissions, nothing to announce
    else res.data.ranges.forEach((r, n) => { if (!r.restricted) read.set(key(ask[n]), { revenue: num(r.revenue), expense: num(r.expense), net: num(r.net_income) }); });
    return read;
  };

  const [days, cats, read] = await Promise.all([
    i.sales ? salesService.salesSummary(companyId, "day", { from: dayFrom, to: today, ...branch }) : null,
    i.sales ? salesService.salesSummary(companyId, "category", { ...current, ...branch }) : null,
    profit ? statements() : null,
  ]);
  const now = read?.get(key(current)), prev = read?.get(key(previous));
  const months = read && monthRanges.map((r) => read.get(key(r)));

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
  } else if (days) unread(days.ok ? "UNKNOWN" : days.code);
  // the report's own order (the largest first); a category whose returns passed its sales is a figure too, only an untouched one is not
  if (cats?.ok) out.categories = cats.data.rows.filter((r) => num(r.net) !== 0).slice(0, 5).map((r) => ({ key: r.key, label: r.label, net: num(r.net) }));
  else if (cats) unread(cats.code);
  if (months?.every((m) => m !== undefined)) out.months = months.map((m, k) => ({ ...monthRanges[k], ...m! }));
  if (now && prev) {
    out.profit = { current: now.net, previous: prev.net, change: change(now.net, prev.net) };
    out.expense = { current: now.expense, previous: prev.expense, change: change(now.expense, prev.expense, false) };
  }
  if (failed) out.failed = true;
  return out;
}
