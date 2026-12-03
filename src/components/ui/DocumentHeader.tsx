import NextLink from "next/link";
import type { ReactNode } from "react";
import { Eyebrow } from "./Eyebrow";
import { DescriptionList } from "./List";
import { StatusBadge } from "./StatusBadge";

export type DocumentStatus = { tone: "draft" | "posted" | "cancelled" | "neutral"; label: string };
/** One step of a document's life: what happened, by whom and when (both already formatted by the caller; absent when unknown). */
export type TimelineStep = { key: string; label: string; who?: string; when?: string };

/**
 * The top of a stock document (transfer, count, write-off, opening stock): its number as the page heading with the status word next
 * to it, the facts (warehouse, branch, reason, version), the steps so far (created, sent, received, posted, reversed, cancelled: who
 * and when) and links to related documents (a reversal and the original it reverses). Actions (buttons) go under it.
 */
export function DocumentHeader({ eyebrow, title, status, meta, timeline, timelineLabel, links, actions }: {
  eyebrow?: ReactNode; title: ReactNode; status: DocumentStatus;
  meta?: { term: ReactNode; value: ReactNode }[];
  timeline: TimelineStep[]; timelineLabel: string;
  links?: { label: string; href: string }[];
  actions?: ReactNode;
}) {
  return (
    <div className="mz-doc-head">
      {eyebrow ? <Eyebrow>{eyebrow}</Eyebrow> : null}
      <div className="mz-doc-head__title">
        <h1 className="mz-h-page">{title}</h1>
        <StatusBadge tone={status.tone}>{status.label}</StatusBadge>
      </div>
      {meta && meta.length > 0 ? <DescriptionList items={meta} /> : null}
      <ol className="mz-timeline" aria-label={timelineLabel}>
        {timeline.map((s) => (
          <li key={s.key} className="mz-timeline__step">
            <span className="mz-timeline__label">{s.label}</span>
            {s.who ? <bdi className="mz-timeline__who">{s.who}</bdi> : null}
            {s.when ? <span className="mz-timeline__when mz-num">{s.when}</span> : null}
          </li>
        ))}
      </ol>
      {links && links.length > 0 ? (
        <div className="mz-row">
          {links.map((l) => <NextLink key={l.href} className="mz-link mz-link--tap" href={l.href}>{l.label}</NextLink>)}
        </div>
      ) : null}
      {actions ? <div className="mz-row">{actions}</div> : null}
    </div>
  );
}
