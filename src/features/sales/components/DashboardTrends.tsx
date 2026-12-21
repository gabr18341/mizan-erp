import { getLocale, getTranslations } from "next-intl/server";
import { BarList, ChartCard, ChartFigure, ChartGrid, PeriodLinks, SplitBar } from "@/components/ui/ChartCard";
import { PairChart, TrendChart } from "@/components/ui/Charts";
import type { PairDatum, TrendDatum } from "@/components/ui/charts-model";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { DashboardTrends as Trends, OwnerDashboard, TrendChange, TrendCompared, TrendPeriod } from "@/types/sales";
import { money } from "./format";

const PERIODS: readonly TrendPeriod[] = ["today", "7d", "month"];

/**
 * The owner understands the state of the business in under a minute, from figures and charts, without opening a report: the period's
 * sales, profit and expenses against the period before (an arrow, green for an improvement, orange for a decline: a rise in expenses is a
 * decline), then the daily sales, the categories, six months of revenue and expense, what customers owe and the branches. Every chart opens
 * its detailed report with the same dates and branch. A block the member may not read is not drawn (its data is absent).
 */
export async function DashboardTrends({ base, trends, data, branch, links }: {
  /** /{companyId} */
  base: string;
  trends: Trends;
  data: OwnerDashboard;
  /** the shell's current branch, kept on every link */
  branch: string | null;
  /** the pages this member may open (the side menu's rule): sales reports, the income statement */
  links: { salesReports: boolean; incomeStatement: boolean; debts: boolean };
}) {
  const [t, locale] = await Promise.all([getTranslations("dashboard.trends"), getLocale()]);
  const rtl = locale.startsWith("ar");
  const nu = `${locale}-u-nu-latn`;
  const dayLong = new Intl.DateTimeFormat(nu, { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
  const dayShort = new Intl.DateTimeFormat(nu, { day: "numeric", month: "numeric", timeZone: "UTC" });
  const monthName = new Intl.DateTimeFormat(nu, { month: "long", timeZone: "UTC" });
  const monthYear = new Intl.DateTimeFormat(nu, { month: "long", year: "numeric", timeZone: "UTC" });
  const at = (d: string) => new Date(`${d}T00:00:00Z`);

  const { period, current } = trends;
  const keep = (href: string) => hrefWithBranch(href, branch);
  const salesHref = (group: string, from: string, to: string) => keep(`${base}/sales/reports?group=${group}&from=${from}&to=${to}`);
  const incomeHref = (from: string, to: string) => keep(`${base}/accounting/reports/income-statement?from=${from}&to=${to}`);
  const pctText = (c: TrendChange) => (c.pct === null ? t("noPct") : `${c.pct > 0 ? "+" : ""}${c.pct}%`);
  const trend = (label: string, c: TrendCompared) => ({
    dir: c.change.dir, good: c.change.good, text: pctText(c.change), vs: t(`vsShort.${period}`),
    sr: t("sr", { label, dir: c.change.dir, pct: c.change.pct === null ? "none" : pctText(c.change), vs: t(`vs.${period}`), good: c.change.good ? "yes" : "no" }),
  });

  const sales = trends.sales;
  const points: TrendDatum[] = (sales?.points ?? []).map((p) => {
    const diff = p.previous === null || p.previous === 0 ? null : Math.round(((p.current - p.previous) / Math.abs(p.previous)) * 1000) / 10;
    return {
      tick: period === "month" ? String(Number(p.day.slice(8, 10))) : dayShort.format(at(p.day)),
      title: dayLong.format(at(p.day)),
      current: p.current, previous: p.previous,
      currentText: money(p.current), previousText: p.previous === null ? null : money(p.previous),
      ...(diff === null || diff === 0 ? {} : { changeText: `${diff > 0 ? "▲ +" : "▼ "}${diff}%`, changeGood: diff > 0 }),
      href: salesHref("day", p.day, p.day),
    };
  });
  const best = sales?.points.reduce<{ day: string; current: number } | null>((b, p) => (p.current > (b?.current ?? 0) ? p : b), null);

  const months = trends.months;
  const pairs: PairDatum[] = (months ?? []).map((m) => ({
    tick: monthName.format(at(m.from)), title: monthYear.format(at(m.from)),
    first: m.revenue, second: m.expense, firstText: money(m.revenue), secondText: money(m.expense),
    note: t("plProfit", { amount: money(m.revenue - m.expense) }), href: incomeHref(m.from, m.to),
  }));

  const sdg = data.receivables?.find((r) => r.currency === "SDG");
  const branches = data.branch_sales && data.branch_sales.length > 1 ? data.branch_sales : null;
  const branchToday = period === "today";

  return (
    <>
      <PeriodLinks label={t("periodLabel")} note={t(`vs.${period}`)} options={PERIODS.map((p) => ({
        label: t(`period.${p}`), current: p === period, testId: `dash-period-${p}`,
        href: keep(p === "month" ? base : `${base}?period=${p}`),
      }))} />

      {sales || trends.profit ? (
        <KpiGrid label={t("label")}>
          {sales ? (
            <KpiCard label={t(`sales.${period}`)} value={money(sales.current)} icon="trend" testId="trend-sales"
              href={links.salesReports ? salesHref("day", current.from, current.to) : undefined}
              trend={trend(t(`sales.${period}`), sales)} spark={sales.points.map((p) => p.current)} />
          ) : null}
          {trends.profit ? (
            <KpiCard label={t("profit")} value={money(trends.profit.current)} icon="chart" testId="trend-profit"
              href={links.incomeStatement ? incomeHref(current.from, current.to) : undefined}
              trend={trend(t("profit"), trends.profit)} spark={months?.map((m) => m.revenue - m.expense)} />
          ) : null}
          {trends.expense ? (
            <KpiCard label={t("expense")} value={money(trends.expense.current)} icon="wallet" testId="trend-expense"
              href={links.incomeStatement ? incomeHref(current.from, current.to) : undefined}
              trend={trend(t("expense"), trends.expense)} spark={months?.map((m) => m.expense)} />
          ) : null}
        </KpiGrid>
      ) : null}

      {sales || trends.categories || months || (sdg && sdg.balance > 0) || branches ? (
        <ChartGrid label={t("label")}>
          {sales ? (
            <ChartCard wide testId="chart-sales" title={t(`salesChart.${period}`)}
              link={links.salesReports ? { href: salesHref("day", sales.points[0].day, sales.points[sales.points.length - 1].day), label: t("detail") } : undefined}
              legend={[{ label: t(`seriesNow.${period}`), tone: "main" }, { label: t(`seriesPrev.${period}`), tone: "prev" }]}
              summary={best ? t("best", { day: dayLong.format(at(best.day)), amount: money(best.current) }) : undefined}
              table={{ caption: t(`salesChart.${period}`), head: [t("dayCol"), t("amountCol")], rows: points.map((p) => [p.title, p.currentText]) }}>
              <TrendChart data={points} rtl={rtl} labels={{ first: t(`seriesNow.${period}`), second: t(`seriesPrev.${period}`), aria: t("salesAria") }} />
            </ChartCard>
          ) : null}

          {trends.categories ? (
            <ChartCard testId="chart-categories" title={t("categories")} summary={trends.categories.length ? t("categoriesNote") : t("categoriesEmpty")}
              link={links.salesReports ? { href: salesHref("category", current.from, current.to), label: t("categoriesLink") } : undefined}>
              <BarList label={t("categories")} rows={trends.categories.map((c) => ({
                key: c.key, label: c.label, value: c.net, valueText: money(c.net),
                href: links.salesReports ? salesHref("category", current.from, current.to) : undefined,
              }))} />
            </ChartCard>
          ) : null}

          {months ? (
            <ChartCard testId="chart-pl" title={t("pl")}
              link={links.incomeStatement ? { href: incomeHref(months[0].from, months[months.length - 1].to), label: t("plLink") } : undefined}
              legend={[{ label: t("revenue"), tone: "main" }, { label: t("expenseShort"), tone: "alt" }]}
              table={{ caption: t("pl"), head: [t("monthCol"), `${t("revenue")} / ${t("expenseShort")}`], rows: pairs.map((p) => [p.title, `${p.firstText} / ${p.secondText}`]) }}>
              <PairChart data={pairs} rtl={rtl} labels={{ first: t("revenue"), second: t("expenseShort"), aria: t("plAria") }} />
            </ChartCard>
          ) : null}

          {sdg && sdg.balance > 0 ? (
            <ChartCard testId="chart-debts" title={t("debts")} link={links.debts ? { href: `${base}/sales/debts`, label: t("debtsLink") } : undefined}>
              <ChartFigure>{money(sdg.balance)}</ChartFigure>
              <SplitBar label={t("debtsAria", { notDue: money(sdg.not_due), overdue: money(sdg.overdue) })}
                parts={[{ value: sdg.not_due, text: t("notDue", { amount: money(sdg.not_due) }) }, { value: sdg.overdue, text: t("overdue", { amount: money(sdg.overdue) }) }]} />
            </ChartCard>
          ) : null}

          {branches ? (
            <ChartCard testId="chart-branches" title={branchToday ? t("branchesToday") : t("branchesMonth")}>
              <BarList label={branchToday ? t("branchesToday") : t("branchesMonth")} rows={[...branches].sort((a, b) => (branchToday ? b.today - a.today : b.month - a.month)).map((b) => {
                const value = branchToday ? b.today : b.month;
                const from = branchToday ? current.to : `${current.to.slice(0, 8)}01`;
                return { key: b.branch_id, label: b.name, value, valueText: money(value),
                  href: links.salesReports ? hrefWithBranch(`${base}/sales/reports?group=day&from=${from}&to=${current.to}`, b.branch_id) : undefined };
              })} />
            </ChartCard>
          ) : null}
        </ChartGrid>
      ) : null}
    </>
  );
}

export { PERIODS as DASHBOARD_PERIODS };
