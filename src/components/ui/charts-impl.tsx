"use client";

import { useRouter } from "next/navigation";
import { Area, Bar, BarChart, CartesianGrid, ComposedChart, Line, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import type { ChartSeriesLabels, PairDatum, TrendDatum } from "./charts-model";
import { compact } from "./charts-model";

/*
 * The Recharts part of the shared charts, fetched on first need (Charts.tsx, bundle budget). Plain by rule: light horizontal grid lines
 * only, no 3D, at most three colours. Colours come from tokens.css through the CSS classes (app.css «dashboard charts»); the hex values
 * here only stand in where a browser ignores the variables. Hovering or touching a point shows its value and date; a click opens the
 * point's report (its `href`, the same filters). `rtl`: time runs from the right, the scale stands on the right.
 */

const NILE = "#0f3d3e";
const GOLD = "#c6601f";
const PREV = "#8fa3a5";
const GRID = "#e9eeee";
const AXIS = { fontSize: 11, fill: "#4a6366" };

type Clicked = { activeTooltipIndex?: number | string | null } | null | undefined;
const indexOf = (s: Clicked) => {
  const i = s?.activeTooltipIndex;
  return i === undefined || i === null ? -1 : Number(i);
};

export function TrendChartImpl({ data, labels, rtl, height = 240 }: { data: TrendDatum[]; labels: ChartSeriesLabels; rtl: boolean; height?: number }) {
  const router = useRouter();
  const hasPrev = data.some((d) => d.previous !== null);
  return (
    <div className="mz-chart__plot" style={{ height }}>
      <ResponsiveContainer width="100%" height="100%">
        <ComposedChart data={data} aria-label={labels.aria} margin={{ top: 8, right: 4, bottom: 0, left: 4 }}
          onClick={(s: Clicked) => { const d = data[indexOf(s)]; if (d) router.push(d.href); }}>
          <CartesianGrid vertical={false} stroke={GRID} />
          <XAxis dataKey="tick" reversed={rtl} tickLine={false} axisLine={false} tick={AXIS} interval="preserveStartEnd" minTickGap={16} />
          <YAxis orientation={rtl ? "right" : "left"} tickLine={false} axisLine={false} tick={AXIS} tickFormatter={compact} width={44} />
          <Tooltip content={<TrendTip labels={labels} />} cursor={{ stroke: "#4a6366", strokeWidth: 1 }} isAnimationActive={false} />
          {hasPrev ? (
            <Line className="mz-chart__s-prev" dataKey="previous" name={labels.second} stroke={PREV} strokeWidth={1.5} strokeDasharray="4 3"
              dot={false} activeDot={false} isAnimationActive={false} connectNulls={false} />
          ) : null}
          <Area className="mz-chart__s-main" dataKey="current" name={labels.first} type="linear" stroke={NILE} strokeWidth={2.5} fill={NILE} fillOpacity={0.07}
            dot={false} activeDot={{ r: 5, strokeWidth: 2, stroke: "#ffffff", fill: NILE }} isAnimationActive={false} />
        </ComposedChart>
      </ResponsiveContainer>
    </div>
  );
}

export function PairChartImpl({ data, labels, rtl, height = 200 }: { data: PairDatum[]; labels: ChartSeriesLabels; rtl: boolean; height?: number }) {
  const router = useRouter();
  const first = <Bar key="first" className="mz-chart__s-main" dataKey="first" name={labels.first} fill={NILE} isAnimationActive={false} />;
  const second = <Bar key="second" className="mz-chart__s-alt" dataKey="second" name={labels.second} fill={GOLD} isAnimationActive={false} />;
  return (
    <div className="mz-chart__plot" style={{ height }}>
      <ResponsiveContainer width="100%" height="100%">
        <BarChart data={data} aria-label={labels.aria} margin={{ top: 8, right: 4, bottom: 0, left: 4 }} barGap={2} barCategoryGap="28%"
          onClick={(s: Clicked) => { const d = data[indexOf(s)]; if (d) router.push(d.href); }}>
          <CartesianGrid vertical={false} stroke={GRID} />
          <XAxis dataKey="tick" reversed={rtl} tickLine={false} axisLine={false} tick={AXIS} interval={0} />
          <YAxis orientation={rtl ? "right" : "left"} tickLine={false} axisLine={false} tick={AXIS} tickFormatter={compact} width={40} />
          <Tooltip content={<PairTip labels={labels} />} cursor={{ fill: "#0f3d3e", fillOpacity: 0.05 }} isAnimationActive={false} />
          {/* the reversed axis turns the months round, not the two bars of a month: the first one stands first in the reading direction too */}
          {rtl ? [second, first] : [first, second]}
        </BarChart>
      </ResponsiveContainer>
    </div>
  );
}

type TipProps<T> = { active?: boolean; payload?: readonly { payload?: T }[]; labels: ChartSeriesLabels };

export function TrendTip({ active, payload, labels }: TipProps<TrendDatum>) {
  const d = payload?.[0]?.payload;
  if (!active || !d) return null;
  return (
    <div className="mz-chart-tip">
      <span className="mz-chart-tip__title">{d.title}</span>
      <span className="mz-chart-tip__value"><bdi dir="ltr">{d.currentText}</bdi></span>
      {d.previousText !== null ? (
        <span className="mz-chart-tip__line">{labels.second}: <bdi dir="ltr">{d.previousText}</bdi>
          {d.changeText ? <> <span className={d.changeGood ? "mz-chart-tip__good" : "mz-chart-tip__bad"}><bdi dir="ltr">{d.changeText}</bdi></span></> : null}
        </span>
      ) : null}
    </div>
  );
}

function PairTip({ active, payload, labels }: TipProps<PairDatum>) {
  const d = payload?.[0]?.payload;
  if (!active || !d) return null;
  return (
    <div className="mz-chart-tip">
      <span className="mz-chart-tip__title">{d.title}</span>
      <span className="mz-chart-tip__line">{labels.first}: <bdi dir="ltr">{d.firstText}</bdi></span>
      <span className="mz-chart-tip__line">{labels.second}: <bdi dir="ltr">{d.secondText}</bdi></span>
      {d.note ? <span className="mz-chart-tip__line">{d.note}</span> : null}
    </div>
  );
}
