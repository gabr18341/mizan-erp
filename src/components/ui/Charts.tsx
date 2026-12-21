"use client";

import { lazyRetry } from "./lazy-retry";
import type { ChartSeriesLabels, PairDatum, TrendDatum } from "./charts-model";

/**
 * The shared charts (client). Recharts is fetched when a chart is first drawn, never in the page's first load (bundle budget, TRD 06 §4);
 * until then, and on a phone line that fails, a box of the chart's height holds its place (no layout shift) and the card's table and link
 * already carry the figures. Wrap them in ChartCard.
 * - TrendChart: a line over time with its compared period dashed (sales by day).
 * - PairChart: two bars per period (revenue and expense by month).
 */
const TrendImpl = lazyRetry(() => import("./charts-impl").then((m) => m.TrendChartImpl));
const PairImpl = lazyRetry(() => import("./charts-impl").then((m) => m.PairChartImpl));

type Props<T> = { data: T[]; labels: ChartSeriesLabels; rtl: boolean; height?: number };

export function TrendChart(p: Props<TrendDatum>) {
  return <TrendImpl {...p} fallback={<Placeholder height={p.height ?? 240} />} />;
}

export function PairChart(p: Props<PairDatum>) {
  return <PairImpl {...p} fallback={<Placeholder height={p.height ?? 200} />} />;
}

function Placeholder({ height }: { height: number }) {
  return <div className="mz-chart__plot mz-chart__plot--wait" style={{ height }} aria-hidden="true" />;
}
