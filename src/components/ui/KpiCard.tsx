import NextLink from "next/link";
import type { CSSProperties, ReactNode } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";

/**
 * One headline figure of a dashboard (PRD 07 §3: the owner's three numbers): the label above, the figure large in tabular digits, a short
 * hint below. With `href` the whole card is a link to the detail (44 px+ target). `value` is already formatted (src/lib/money); the figure is
 * an <output> so tests and screen readers find it by `testId`. Lay cards out with KpiGrid: one column on a phone, three from 640 px.
 */
export function KpiCard({ label, value, unit, hint, href, tone, testId, icon, trend, spark }: {
  label: string;
  value: string;
  /** Currency or unit, shown small before the figure (an LTR isolate keeps "SDG 1,025.00" in order). */
  unit?: string;
  hint?: ReactNode;
  href?: string;
  /** warn = needs attention (gold rule), bad = stopped (red rule), not colour alone: the hint says why. */
  tone?: "warn" | "bad";
  testId?: string;
  /** A line icon in a tile beside the label (decorative). */
  icon?: IconName;
  /**
   * The change against the compared period: an arrow by the direction, coloured by the meaning (good = green, bad = orange; a rise in
   * expenses is bad; null = nothing to judge by: no arrow, no colour), never by colour alone: `text` is the signed figure, `vs` what it is compared with, `sr` the sentence read aloud.
   */
  trend?: { dir: "up" | "down" | "flat"; good: boolean | null; text: string; vs: string; sr: string };
  /** a small line of the figure over time, oldest first (decorative: the trend says it in words) */
  spark?: number[];
}) {
  const body = (
    <>
      {icon ? (
        <span className="mz-kpi__head"><span className="mz-kpi__label">{label}</span><span className="mz-kpi__icon"><Icon name={icon} /></span></span>
      ) : <span className="mz-kpi__label">{label}</span>}
      <output className="mz-kpi__value" data-testid={testId} style={{ "--chars": (unit ? unit.length + 1 : 0) + value.length } as CSSProperties}>
        <bdi dir="ltr">
          {unit ? <span className="mz-kpi__unit">{unit}</span> : null}
          {value}
        </bdi>
      </output>
      {trend ? (
        <span className={`mz-kpi__trend mz-kpi__trend--${trend.good === null ? "flat" : trend.good ? "good" : "bad"}`}>
          <span aria-hidden="true">
            {trend.good === null ? null : <svg className="mz-kpi__arrow" viewBox="0 0 12 12"><path d={trend.dir === "up" ? "M6 1.5l5 7.5H1z" : "M6 10.5L1 3h10z"} /></svg>}
            <bdi dir="ltr">{trend.text}</bdi> <span className="mz-kpi__vs">{trend.vs}</span>
          </span>
          <span className="mz-sr">{trend.sr}</span>
        </span>
      ) : null}
      {hint ? <span className="mz-kpi__hint">{hint}</span> : null}
      {spark && spark.length > 1 ? <Spark values={spark} /> : null}
    </>
  );
  const cls = `mz-kpi${tone ? ` mz-kpi--${tone}` : ""}${href ? " mz-kpi--link" : ""}`;
  return href ? <NextLink className={cls} href={href}>{body}</NextLink> : <div className={cls}>{body}</div>;
}

/** The row of KpiCards: a list, so a screen reader says how many figures there are. `pairs`: two beside each other on a phone (short counts). */
export function KpiGrid({ label, pairs, children }: { label: string; pairs?: boolean; children: ReactNode }) {
  return <section className={pairs ? "mz-kpis mz-kpis--pairs" : "mz-kpis"} aria-label={label}>{children}</section>;
}

/** The card's small trend line: time runs with the reading direction (the start of the line is the oldest), no axis, no labels. */
function Spark({ values }: { values: number[] }) {
  const min = Math.min(...values);
  const span = Math.max(...values) - min || 1;
  const pts = values.map((v, i) => `${((i / (values.length - 1)) * 100).toFixed(2)},${(22 - ((v - min) / span) * 20).toFixed(2)}`).join(" ");
  return (
    <svg className="mz-kpi__spark" viewBox="0 0 100 24" preserveAspectRatio="none" aria-hidden="true" focusable="false">
      <polyline points={pts} fill="none" vectorEffect="non-scaling-stroke" />
    </svg>
  );
}
