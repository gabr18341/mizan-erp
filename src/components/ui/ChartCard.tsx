import NextLink from "next/link";
import type { ReactNode } from "react";

/**
 * A dashboard chart in its card (server-safe): the title, the way to the detailed report, an optional legend, the chart, a one-line
 * summary, and the figures as a table for screen readers (the chart itself is for the eye; its keyboard layer moves the tooltip).
 */
export function ChartCard({ title, link, legend, summary, table, children, testId, wide }: {
  title: string;
  /** the detailed report with the same filters */
  link?: { href: string; label: string };
  legend?: { label: string; tone: "main" | "prev" | "alt" }[];
  summary?: ReactNode;
  /** the figures read by screen readers in place of the drawing: a row's name, then one value per line or bar of the chart */
  table?: { caption: string; head: string[]; rows: string[][] };
  children: ReactNode;
  testId?: string;
  /** two columns wide from the desktop layout up */
  wide?: boolean;
}) {
  return (
    <figure className={`mz-chart${wide ? " mz-chart--wide" : ""}`} data-testid={testId}>
      <figcaption className="mz-chart__head">
        <span className="mz-chart__title">{title}</span>
        {link ? <NextLink className="mz-chart__link" href={link.href}>{link.label}</NextLink> : null}
      </figcaption>
      {legend?.length ? (
        <ul className="mz-chart__legend">
          {legend.map((l) => <li key={l.label}><span className={`mz-chart__key mz-chart__key--${l.tone}`} aria-hidden="true" />{l.label}</li>)}
        </ul>
      ) : null}
      {children}
      {table ? (
        // the box is what is cut to a point: a table never gets narrower than its words, and would widen a phone's page
        <div className="mz-chart__sr">
          <table>
            <caption>{table.caption}</caption>
            <thead><tr>{table.head.map((h) => <th key={h} scope="col">{h}</th>)}</tr></thead>
            <tbody>{table.rows.map(([name, ...values]) => <tr key={name}><th scope="row">{name}</th>{values.map((v, i) => <td key={table.head[i + 1]}><bdi>{v}</bdi></td>)}</tr>)}</tbody>
          </table>
        </div>
      ) : null}
      {summary ? <p className="mz-chart__summary">{summary}</p> : null}
    </figure>
  );
}

/**
 * Ranked bars, one colour (a share of the largest), each row a link to its report: sales by category, by branch. The label and the
 * exact figure are text, so the bars need no tooltip and read well on a phone.
 */
export function BarList({ rows, label }: { label: string; rows: { key: string; label: string; value: number; valueText: string; href?: string }[] }) {
  const max = Math.max(...rows.map((r) => r.value), 0);
  return (
    <ul className="mz-chart-bars" aria-label={label}>
      {rows.map((r) => {
        const body = (
          <>
            <span className="mz-chart-bars__label"><bdi>{r.label}</bdi></span>
            <span className="mz-chart-bars__track" aria-hidden="true">
              <span className="mz-chart-bars__fill" style={{ inlineSize: `${r.value > 0 ? Math.max((r.value / max) * 100, 1) : 0}%` }} />
            </span>
            <span className="mz-chart-bars__value"><bdi dir="ltr">{r.valueText}</bdi></span>
          </>
        );
        return <li key={r.key}>{r.href ? <NextLink className="mz-chart-bars__row" href={r.href}>{body}</NextLink> : <span className="mz-chart-bars__row">{body}</span>}</li>;
      })}
    </ul>
  );
}

/** One bar split in two (what customers owe: not yet due, overdue), with its two parts written out below it, and a `note` on what they leave out. */
export function SplitBar({ parts, label, note }: { label: string; note?: string; parts: [{ value: number; text: string }, { value: number; text: string }] }) {
  const total = parts[0].value + parts[1].value;
  const share = (v: number) => (total > 0 ? `${(v / total) * 100}%` : "0%");
  return (
    <div className="mz-chart-split">
      <div className="mz-chart-split__bar" role="img" aria-label={label}>
        <span className="mz-chart-split__a" style={{ inlineSize: share(parts[0].value) }} />
        <span className="mz-chart-split__b" style={{ inlineSize: share(parts[1].value) }} />
      </div>
      <ul className="mz-chart__legend">
        <li><span className="mz-chart__key mz-chart__key--main" aria-hidden="true" />{parts[0].text}</li>
        <li><span className="mz-chart__key mz-chart__key--alt" aria-hidden="true" />{parts[1].text}</li>
      </ul>
      {note ? <p className="mz-chart__summary">{note}</p> : null}
    </div>
  );
}

/**
 * One bar split into its parts (the companies by where they stand), each part written out below with its figure and, with `href`, a link to what
 * it counts. The tones follow the meaning and stay apart from their neighbours; the words carry it without them.
 */
export function PartsBar({ parts, label }: { label: string; parts: { key: string; label: string; value: number; tone: "main" | "calm" | "warn" | "off" | "bad"; href?: string }[] }) {
  return (
    <div className="mz-chart-parts">
      <div className="mz-chart-parts__bar" aria-hidden="true">
        {parts.filter((p) => p.value > 0).map((p) => <span key={p.key} className={`mz-chart-parts__part mz-chart-parts__part--${p.tone}`} style={{ flexGrow: p.value }} />)}
      </div>
      <ul className="mz-chart-parts__list" aria-label={label}>
        {parts.map((p) => {
          const body = (
            <>
              <span className={`mz-chart-parts__key mz-chart-parts__part--${p.tone}`} aria-hidden="true" />
              <span>{p.label}</span>
              <span className="mz-chart-parts__value">{p.value}</span>
            </>
          );
          return <li key={p.key}>{p.href ? <NextLink className="mz-chart-parts__row" href={p.href}>{body}</NextLink> : <span className="mz-chart-parts__row">{body}</span>}</li>;
        })}
      </ul>
    </div>
  );
}

/** The dashboard's cards of charts: one column on a phone, three from 900 px (a `wide` card takes two). */
export function ChartGrid({ label, children }: { label: string; children: ReactNode }) {
  return <section className="mz-dash-charts" aria-label={label}>{children}</section>;
}

/** A large figure inside a chart card (the total the bar below divides). */
export function ChartFigure({ children, testId }: { children: ReactNode; testId?: string }) {
  return <output className="mz-dash-figure" data-testid={testId}><bdi dir="ltr">{children}</bdi></output>;
}

/** The period the dashboard compares, as links (the page reads it from the address, so it is shareable and works without script). */
export function PeriodLinks({ label, options, note }: { label: string; note?: string; options: { href: string; label: string; current: boolean; testId?: string }[] }) {
  return (
    <div className="mz-dash-periodbar">
      <nav className="mz-dash-period" aria-label={label}>
        {options.map((o) => (
          <NextLink key={o.href} className="mz-dash-period__opt" href={o.href} aria-current={o.current ? "page" : undefined} data-testid={o.testId}
            scroll={false}>{o.label}</NextLink>
        ))}
      </nav>
      {note ? <span className="mz-dash-period__note">{note}</span> : null}
    </div>
  );
}
