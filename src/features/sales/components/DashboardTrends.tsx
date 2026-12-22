import { getLocale, getTranslations } from "next-intl/server";
import { Fragment, Suspense } from "react";
import { Alert } from "@/components/ui/Alert";
import { BarList, ChartCard, ChartFigure, ChartGrid, PeriodLinks, SplitBar } from "@/components/ui/ChartCard";
import { PairChart, TrendChart } from "@/components/ui/Charts";
import type { PairDatum, TrendDatum } from "@/components/ui/charts-model";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { Text } from "@/components/ui/text";
import { SkeletonGroup, SkeletonTrends } from "@/components/ui/Skeleton";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { DashboardTrends as Trends, OwnerDashboard, TrendChange, TrendCompared, TrendPeriod, TrendsBlock } from "@/types/sales";
import { change, daysBetween, piastres } from "../trend-math";
import { money } from "./format";

const PERIODS: readonly TrendPeriod[] = ["today", "7d", "month"];

/**
 * The owner understands the state of the business in under a minute, from figures and charts, without opening a report: the period's
 * sales, profit and expenses against the period before (an arrow, green for an improvement, orange for a decline: a rise in expenses is a
 * decline), then the daily sales, the categories, six months of revenue and expense, what customers owe and the branches. Every chart opens
 * its detailed report with the same dates and branch. A block the member may not read is not drawn (its data is absent). The figures are read
 * after the rest of the dashboard, which does not wait for them: their place is held until they come.
 */
export async function DashboardTrends({ block, ...rest }: Shown & { block: TrendsBlock }) {
  const t = await getTranslations("dashboard.trends");
  const keep = (href: string) => hrefWithBranch(href, rest.branch);
  return (
    <>
      {block.sales || block.profit || severalBranches(rest.data) ? (
        <PeriodLinks label={t("periodLabel")} note={t(`vs.${block.period}`)} options={PERIODS.map((p) => ({
          label: t(`period.${p}`), current: p === block.period, testId: `dash-period-${p}`,
          href: keep(p === "month" ? rest.base : `${rest.base}?period=${p}`),
        }))} />
      ) : null}
      <Suspense fallback={<SkeletonGroup label={t("loading")}><SkeletonTrends sales={block.sales} profit={block.profit} debts={owing(rest.data).map((r) => credit(r) > 0)} branches={severalBranches(rest.data)?.length ?? 0} /></SkeletonGroup>}>
        <TrendFigures load={block.load} {...rest} />
      </Suspense>
    </>
  );
}

type Shown = {
  /** /{companyId} */
  base: string;
  data: OwnerDashboard;
  /** the shell's current branch, kept on every link */
  branch: string | null;
  /** the pages this member may open (the side menu's rule): sales reports, the income statement */
  links: { salesReports: boolean; incomeStatement: boolean; debts: boolean };
  /** the branches a page can be narrowed to (the active ones); absent = all */
  openBranches?: readonly string[];
};

const severalBranches = (data: OwnerDashboard) => (data.branch_sales && data.branch_sales.length > 1 ? data.branch_sales : null);
type Owed = NonNullable<OwnerDashboard["receivables"]>[number];
/** What customers have with us in a currency (paid ahead): the balance is their debts less it. */
const credit = (r: Owed) => (piastres(r.not_due) + piastres(r.overdue) - piastres(r.balance)) / 100;
/** The currencies with something to say: debts, or only what customers paid ahead (a balance below zero, as the card at the top says). */
const owing = (data: OwnerDashboard) => (data.receivables ?? []).filter((r) => r.not_due > 0 || r.overdue > 0 || credit(r) > 0);
/** Whether there is anything to draw: a member who reads none of it (a storekeeper) gets no empty heading. */
export const hasTrends = (block: TrendsBlock, data: OwnerDashboard) => block.sales || block.profit || !!severalBranches(data) || owing(data).length > 0;

async function TrendFigures({ load, base, data, branch, links, openBranches }: Shown & { load: Trends | Promise<Trends> }) {
  const [trends, t, tr, locale] = await Promise.all([load, getTranslations("dashboard.trends"), getTranslations("sales.reports"), getLocale()]);
  const rtl = locale.startsWith("ar");
  const nu = `${locale}-u-nu-latn`;
  const dayLong = new Intl.DateTimeFormat(nu, { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
  const dayShort = new Intl.DateTimeFormat(nu, { day: "numeric", month: "numeric", timeZone: "UTC" });
  // six names under six pairs of bars: «Sep» in English, where the whole names run into each other; the Arabic ones are the same either way
  const monthName = new Intl.DateTimeFormat(nu, { month: "short", timeZone: "UTC" });
  const monthYear = new Intl.DateTimeFormat(nu, { month: "long", year: "numeric", timeZone: "UTC" });
  const at = (d: string) => new Date(`${d}T00:00:00Z`);

  const { period, current, previous } = trends;
  const keep = (href: string) => hrefWithBranch(href, branch);
  const salesHref = (group: string, from: string, to: string) => keep(`${base}/sales/reports?group=${group}&from=${from}&to=${to}`);
  const incomeHref = (from: string, to: string) => keep(`${base}/accounting/reports/income-statement?from=${from}&to=${to}`);
  const pctFmt = new Intl.NumberFormat("en", { maximumFractionDigits: 1, signDisplay: "exceptZero" });
  const pctText = (c: TrendChange) => (c.pct === null ? t("noPct") : `${pctFmt.format(c.pct)}%`);
  const trend = (label: string, c: TrendCompared) => ({
    dir: c.change.dir, good: c.change.good, text: pctText(c.change), vs: c.change.pct === null ? t("zeroBefore") : t(`vsShort.${period}`),
    sr: t("sr", { label, dir: c.change.dir, pct: c.change.pct === null ? "none" : pctText(c.change), vs: t(`vs.${period}`), good: c.change.good === null ? "none" : c.change.good ? "yes" : "no" }),
  });

  const sales = trends.sales;
  const points: TrendDatum[] = (sales?.points ?? []).map((p) => {
    const diff = p.previous === null ? null : change(p.current, p.previous).pct;
    return {
      tick: period === "month" ? String(Number(p.day.slice(8, 10))) : dayShort.format(at(p.day)),
      title: dayLong.format(at(p.day)),
      current: p.current, previous: p.previous,
      currentText: money(p.current), previousText: p.previous === null ? null : money(p.previous),
      ...(diff === null || diff === 0 ? {} : { changeText: `${diff > 0 ? "▲" : "▼"} ${pctFmt.format(diff)}%`, changeGood: diff > 0 }),
      href: salesHref("day", p.day, p.day),
    };
  });
  const best = sales?.points.reduce<{ day: string; current: number } | null>((b, p) => (p.current > (b?.current ?? 0) ? p : b), null);

  const months = trends.months;
  const pairs: PairDatum[] = (months ?? []).map((m) => ({
    tick: monthName.format(at(m.from)), title: monthYear.format(at(m.from)),
    first: m.revenue, second: m.expense, firstText: money(m.revenue), secondText: money(m.expense),
    note: t("plProfit", { amount: money(m.net) }), href: incomeHref(m.from, m.to),
  }));

  const debts = owing(data);
  const branches = severalBranches(data);
  const branchToday = period === "today";
  // the end of a long month against a shorter one: more days on one side, so it is said beside the figures
  const [nowDays, prevDays] = [current, previous].map((r) => daysBetween(r.from, r.to).length);

  return (
    <>
      {trends.failed ? <Alert tone="warning"><span data-testid="trends-failed">{t("failed")}</span></Alert> : null}
      {nowDays !== prevDays && (sales || trends.profit) ? <Text variant="meta" testId="trends-shorter">{t("prevShorter", { previous: prevDays, current: nowDays })}</Text> : null}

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
              trend={trend(t("profit"), trends.profit)} spark={months?.map((m) => m.net)} />
          ) : null}
          {trends.expense ? (
            <KpiCard label={t("expense")} value={money(trends.expense.current)} icon="wallet" testId="trend-expense"
              href={links.incomeStatement ? incomeHref(current.from, current.to) : undefined}
              trend={trend(t("expense"), trends.expense)} spark={months?.map((m) => m.expense)} />
          ) : null}
        </KpiGrid>
      ) : null}

      {sales || trends.categories || months || debts.length > 0 || branches ? (
        <ChartGrid label={t("label")}>
          {sales ? (
            <ChartCard wide testId="chart-sales" title={t(`salesChart.${period}`)}
              link={links.salesReports ? { href: salesHref("day", sales.points[0].day, sales.points[sales.points.length - 1].day), label: t("detail") } : undefined}
              legend={[{ label: t(`seriesNow.${period}`), tone: "main" }, { label: t(`seriesPrev.${period}`), tone: "prev" }]}
              summary={best ? t("best", { day: dayLong.format(at(best.day)), amount: money(best.current) }) : undefined}
              table={{ caption: t(`salesChart.${period}`), head: [t("dayCol"), t(`seriesNow.${period}`), t(`seriesPrev.${period}`)], rows: points.map((p) => [p.title, p.currentText, p.previousText ?? t("noPct")]) }}>
              <TrendChart data={points} rtl={rtl} labels={{ first: t(`seriesNow.${period}`), second: t(`seriesPrev.${period}`), aria: t("salesAria") }} />
            </ChartCard>
          ) : null}

          {trends.categories ? (
            <ChartCard testId="chart-categories" title={t("categories")} summary={trends.categories.length ? t("categoriesNote") : t("categoriesEmpty")}
              link={links.salesReports ? { href: salesHref("category", current.from, current.to), label: t("categoriesLink") } : undefined}>
              <BarList label={t("categories")} rows={trends.categories.map((c) => ({
                key: c.key, label: c.key === "none" ? tr("noCategory") : c.label, value: c.net, valueText: money(c.net),
                href: links.salesReports ? salesHref("category", current.from, current.to) : undefined,
              }))} />
            </ChartCard>
          ) : null}

          {months ? (
            <ChartCard testId="chart-pl" title={t("pl")}
              link={links.incomeStatement ? { href: incomeHref(months[0].from, months[months.length - 1].to), label: t("plLink") } : undefined}
              legend={[{ label: t("revenue"), tone: "main" }, { label: t("expenseShort"), tone: "alt" }]}
              table={{ caption: t("pl"), head: [t("monthCol"), t("revenue"), t("expenseShort")], rows: pairs.map((p) => [p.title, p.firstText, p.secondText]) }}>
              <PairChart data={pairs} rtl={rtl} labels={{ first: t("revenue"), second: t("expenseShort"), aria: t("plAria") }} />
            </ChartCard>
          ) : null}

          {debts.length > 0 ? (
            <ChartCard testId="chart-debts" title={t("debts")} link={links.debts ? { href: keep(`${base}/sales/debts`), label: t("debtsLink") } : undefined}>
              {debts.map((r) => {
                const m = (v: number) => money(v, r.currency);
                return (
                  <Fragment key={r.currency}>
                    <ChartFigure>{m(r.balance)}</ChartFigure>
                    {/* the balance is the debts less what customers have with us: said when there is any, or the parts would not add up to it */}
                    <SplitBar note={credit(r) > 0 ? t("credit", { amount: m(credit(r)) }) : undefined} label={t("debtsAria", { notDue: m(r.not_due), overdue: m(r.overdue) })}
                      parts={[{ value: r.not_due, text: t("notDue", { amount: m(r.not_due) }) }, { value: r.overdue, text: t("overdue", { amount: m(r.overdue) }) }]} />
                  </Fragment>
                );
              })}
            </ChartCard>
          ) : null}

          {branches ? (
            <ChartCard testId="chart-branches" title={branchToday ? t("branchesToday") : t("branchesMonth")}>
              <BarList label={branchToday ? t("branchesToday") : t("branchesMonth")} rows={[...branches].sort((a, b) => (branchToday ? b.today - a.today : b.month - a.month)).map((b) => {
                const value = branchToday ? b.today : b.month;
                const from = branchToday ? current.to : `${current.to.slice(0, 8)}01`;
                return { key: b.branch_id, label: b.name, value, valueText: money(value),
                  // a stopped branch cannot be chosen in the shell: its link would open every branch's report, so it has none
                  href: links.salesReports && (openBranches?.includes(b.branch_id) ?? true) ? hrefWithBranch(`${base}/sales/reports?group=day&from=${from}&to=${current.to}`, b.branch_id) : undefined };
              })} />
            </ChartCard>
          ) : null}
        </ChartGrid>
      ) : null}
    </>
  );
}
