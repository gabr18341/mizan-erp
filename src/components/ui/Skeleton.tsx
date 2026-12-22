import type { ReactNode } from "react";

/**
 * Placeholders that hold the shape of what is loading (no layout shift when it arrives) with a soft shimmer (still under
 * prefers-reduced-motion). Decorative: the group is one polite status named by `label` (SkeletonGroup / PageSkeleton).
 */
type Width = "full" | "3/4" | "2/3" | "1/2" | "1/3" | "1/4";
export function Skeleton({ width = "full", height = "text" }: { width?: Width; height?: "text" | "title" | "figure" | "field" | "block" | "icon" | "spark" }) {
  return <span className={`mz-skel mz-skel--h-${height} mz-skel--w-${width.replace("/", "-")}`} aria-hidden="true" />;
}

/** Lines of text: the last one shorter, as a paragraph ends. */
export function SkeletonText({ lines = 2 }: { lines?: number }) {
  return (
    <span className="mz-skel-lines" aria-hidden="true">
      {Array.from({ length: lines }, (_, i) => <Skeleton key={i} width={i === lines - 1 && lines > 1 ? "2/3" : "full"} />)}
    </span>
  );
}

/** A busy region: announced once by its label, its placeholders hidden from assistive technology. */
export function SkeletonGroup({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="mz-skel-group" role="status" aria-busy="true" aria-live="polite">
      <span className="mz-sr">{label}</span>
      <div aria-hidden="true" className="mz-skel-group__body">{children}</div>
    </div>
  );
}

/** The figures row of a dashboard (KpiGrid's shape); `spark`: each card ends with its small trend line (the trends' cards). */
export function SkeletonKpis({ count = 3, spark = false }: { count?: number; spark?: boolean }) {
  return (
    <div className="mz-kpis">
      {Array.from({ length: count }, (_, i) => (
        <div key={i} className="mz-kpi mz-kpi--skel">
          <span className="mz-kpi__head"><Skeleton width="1/2" /><Skeleton height="icon" width="1/4" /></span>
          <Skeleton height="figure" width="2/3" />
          <Skeleton width="3/4" />
          {spark ? <Skeleton height="spark" /> : null}
        </div>
      ))}
    </div>
  );
}

/** A chart card of the owner's dashboard (ChartCard's frame): its title and link, then a plot box or bar rows of the same height. */
function SkeletonChart({ kind, wide = false, rows = 5, link = true, children }: {
  kind: "plot" | "bars" | "split"; wide?: boolean;
  /** how many bars are coming, when it is known */
  rows?: number;
  /** the card has a way to its report (its head is then as high as the link) */
  link?: boolean; children?: ReactNode;
}) {
  return (
    <div className={`mz-chart mz-skel-chart${wide ? " mz-chart--wide" : ""}`}>
      <span className={`mz-chart__head${link ? " mz-skel-chart__head" : ""}`}><Skeleton width="1/3" height="title" />{link ? <Skeleton width="1/4" /> : null}</span>
      {kind === "plot" ? <span className="mz-skel-chart__legend"><Skeleton width="1/3" /></span> : null}
      {kind === "plot" ? <span className={`mz-skel-chart__plot${wide ? " mz-skel-chart__plot--tall" : ""}`} /> : null}
      {kind === "bars" ? (
        <span className="mz-skel-chart__bars">
          {Array.from({ length: rows }, (_, i) => (["3/4", "2/3", "1/2", "1/3", "1/4"] as const)[Math.min(i, 4)]).map((w, i) => (
            <span key={i} className="mz-skel-chart__bar"><Skeleton width="1/3" /><Skeleton width={w} /></span>
          ))}
        </span>
      ) : null}
      {children}
    </div>
  );
}

/**
 * The compared figures and the charts under the period tabs: also what holds their place while they are read after the rest of the dashboard,
 * when what this member gets is known: his reports, a debt per currency (true: with the line on what customers paid ahead) and the branches.
 */
export function SkeletonTrends({ sales = true, profit = true, debts = [false], branches = 2 }: { sales?: boolean; profit?: boolean; debts?: boolean[]; branches?: number }) {
  const cards = (sales ? 1 : 0) + (profit ? 2 : 0);
  return (
    <>
      {cards ? <SkeletonKpis count={cards} spark /> : null}
      <div className="mz-dash-charts">
        {sales ? <SkeletonChart kind="plot" wide><span className="mz-skel-chart__legend"><Skeleton width="1/2" /></span></SkeletonChart> : null}
        {sales ? <SkeletonChart kind="bars"><span className="mz-skel-chart__legend"><Skeleton width="1/2" /></span></SkeletonChart> : null}
        {profit ? <SkeletonChart kind="plot" /> : null}
        {debts.length ? (
          <SkeletonChart kind="split">
            {debts.map((note, i) => (
              <span key={i} className="mz-skel-chart__split"><Skeleton height="figure" width="2/3" /><Skeleton height="title" /><span className="mz-skel-chart__legend"><Skeleton width="1/2" /></span><span className="mz-skel-chart__legend"><Skeleton width="1/2" /></span>{note ? <span className="mz-skel-chart__legend"><Skeleton width="1/2" /></span> : null}</span>
            ))}
          </SkeletonChart>
        ) : null}
        {branches ? <SkeletonChart kind="bars" rows={branches} link={false} /> : null}
      </div>
    </>
  );
}

/**
 * The owner's dashboard (OwnerDashboard): today's three figures, then «اتجاه شغلك» with its period tabs, the three compared figures
 * with their lines and the charts (the day-by-day sales wide, the categories, revenue against expenses, debts, branches), then the
 * quick actions.
 */
function SkeletonOwnerDashboard() {
  return (
    <>
      <SkeletonKpis />
      <div className="mz-skel-section">
        <Skeleton height="title" width="1/4" />
        <span className="mz-skel-tabs"><Skeleton height="field" /><Skeleton height="field" /><Skeleton height="field" /></span>
        <SkeletonTrends />
      </div>
      <div className="mz-skel-section">
        <Skeleton height="title" width="1/4" />
        <span className="mz-skel-actions"><Skeleton height="field" /><Skeleton height="field" /><Skeleton height="field" /><Skeleton height="field" /></span>
      </div>
    </>
  );
}

/** The cards of a hub page (NavCardGrid's shape). */
export function SkeletonNavCards({ count = 6 }: { count?: number }) {
  return (
    <div className="mz-navcards">
      {Array.from({ length: count }, (_, i) => (
        <div key={i} className="mz-navcard mz-navcard--skel">
          <span className="mz-navcard__icon" />
          <span className="mz-navcard__text"><Skeleton width="1/2" height="title" /><Skeleton width="3/4" /></span>
        </div>
      ))}
    </div>
  );
}

/** A table: a header line and `rows` rows of `columns` cells (the first one wider: the name). */
export function SkeletonTable({ rows = 6, columns = 4 }: { rows?: number; columns?: number }) {
  const row = (head: boolean, k: number) => (
    <div key={k} className={head ? "mz-skel-table__row mz-skel-table__row--head" : "mz-skel-table__row"}>
      {Array.from({ length: columns }, (_, c) => <Skeleton key={c} width={c === 0 ? "3/4" : "1/2"} />)}
    </div>
  );
  return <div className="mz-skel-table">{row(true, -1)}{Array.from({ length: rows }, (_, r) => row(false, r))}</div>;
}

/** A form: labelled fields and the submit button. */
export function SkeletonForm({ fields = 4 }: { fields?: number }) {
  return (
    <div className="mz-skel-form">
      {Array.from({ length: fields }, (_, i) => (
        <span key={i} className="mz-skel-form__field"><Skeleton width="1/3" /><Skeleton height="field" /></span>
      ))}
      <Skeleton height="field" width="1/3" />
    </div>
  );
}

/** The page header (eyebrow, title, intro) every screen starts with. */
export function SkeletonHeader() {
  return (
    <div className="mz-skel-header">
      <Skeleton width="1/4" />
      <Skeleton height="title" width="1/2" />
      <Skeleton width="2/3" />
    </div>
  );
}

export type PageSkeletonVariant = "hub" | "list" | "detail" | "form" | "dashboard" | "report";

/** A whole page while its data loads, in the shape of the page that is coming (Suspense fallback / loading.tsx). */
export function PageSkeleton({ variant = "list", label }: { variant?: PageSkeletonVariant; label: string }) {
  return (
    <SkeletonGroup label={label}>
      <SkeletonHeader />
      {variant === "hub" ? <SkeletonNavCards /> : null}
      {variant === "dashboard" ? <SkeletonOwnerDashboard /> : null}
      {variant === "list" ? <div className="mz-card"><SkeletonTable /></div> : null}
      {variant === "report" ? <><div className="mz-card"><SkeletonForm fields={2} /></div><div className="mz-card"><SkeletonTable rows={8} columns={5} /></div></> : null}
      {variant === "detail" ? <><SkeletonKpis count={3} /><div className="mz-card"><SkeletonTable rows={4} /></div></> : null}
      {variant === "form" ? <div className="mz-card"><SkeletonForm /></div> : null}
    </SkeletonGroup>
  );
}
