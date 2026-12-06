import NextLink from "next/link";
import type { ReactNode } from "react";

/**
 * One headline figure of a dashboard (PRD 07 §3: the owner's three numbers): the label above, the figure large in tabular digits, a short
 * hint below. With `href` the whole card is a link to the detail (44 px+ target). `value` is already formatted (src/lib/money); the figure is
 * an <output> so tests and screen readers find it by `testId`. Lay cards out with KpiGrid: one column on a phone, three from 640 px.
 */
export function KpiCard({ label, value, unit, hint, href, tone, testId }: {
  label: string;
  value: string;
  /** Currency or unit, shown small before the figure (an LTR isolate keeps "SDG 1,025.00" in order). */
  unit?: string;
  hint?: ReactNode;
  href?: string;
  /** warn = needs attention (gold rule), not colour alone: the hint says why. */
  tone?: "warn";
  testId?: string;
}) {
  const body = (
    <>
      <span className="mz-kpi__label">{label}</span>
      <output className="mz-kpi__value" data-testid={testId}>
        <bdi dir="ltr">
          {unit ? <span className="mz-kpi__unit">{unit}</span> : null}
          {value}
        </bdi>
      </output>
      {hint ? <span className="mz-kpi__hint">{hint}</span> : null}
    </>
  );
  const cls = `mz-kpi${tone === "warn" ? " mz-kpi--warn" : ""}${href ? " mz-kpi--link" : ""}`;
  return href ? <NextLink className={cls} href={href}>{body}</NextLink> : <div className={cls}>{body}</div>;
}

/** The row of KpiCards: a list, so a screen reader says how many figures there are. */
export function KpiGrid({ label, children }: { label: string; children: ReactNode }) {
  return <section className="mz-kpis" aria-label={label}>{children}</section>;
}
