import { Fragment } from "react";
import { Link } from "./Link";

type Piece = { text: string; ltr?: boolean; href?: string };
export type OperationRow = {
  id: number; day: string; time: string; who: string; email: string | null; title: Piece[]; facts: { label: string; before?: string; value: string }[];
  notes: Piece[][]; documents: Piece[]; documentsMore: string | null;
};

/** an amount or a number reads from left to right in both languages */
const value = (v: string) => <bdi dir={/^-?\d/.test(v) ? "ltr" : undefined}>{v}</bdi>;
const text = (p: Piece) => <bdi dir={p.ltr ? "ltr" : undefined}>{p.text}</bdi>;
const Pieces = ({ of }: { of: Piece[] }) => of.map((p, i) => <Fragment key={i}>{p.href ? <Link href={p.href}>{text(p)}</Link> : p.ltr ? text(p) : p.text}</Fragment>);

/** The operations of a page under their days: the time, who, and the sentence with what changed under it. */
export function OperationList({ rows }: { rows: OperationRow[] }) {
  const days = [...new Set(rows.map((r) => r.day))];
  return days.map((day) => (
    <section key={day} className="mz-oplog" aria-labelledby={`day-${day}`}>
      <h2 id={`day-${day}`} className="mz-oplog__day"><bdi dir="ltr">{day}</bdi></h2>
      <ol className="mz-oplog__rows">
        {rows.filter((r) => r.day === day).map((r) => (
          <li className="mz-oplog__row" key={r.id} data-testid={`audit-${r.id}`}>
            <time className="mz-oplog__time"><bdi dir="ltr">{r.time}</bdi></time>
            <span className="mz-oplog__who">{r.who}{r.email ? <small className="mz-oplog__mail"><bdi dir="ltr">{r.email}</bdi></small> : null}</span>
            <div className="mz-oplog__what">
              <p className="mz-oplog__title"><Pieces of={r.title} /></p>
              {r.documents.length > 0 ? <p className="mz-oplog__facts">{r.documents.map((d, i) => <span key={i}><Pieces of={[d]} /></span>)}{r.documentsMore ? <span>{r.documentsMore}</span> : null}</p> : null}
              {r.facts.length > 0 ? (
                <p className="mz-oplog__facts">
                  {r.facts.map((f, i) => (
                    <span key={i}>{f.label ? `${f.label}: ` : ""}{f.before !== undefined ? <>{value(f.before)}<span className="mz-oplog__arrow" aria-hidden="true" /></> : null}{f.label ? <b className="mz-oplog__value">{value(f.value)}</b> : f.value}</span>
                  ))}
                </p>
              ) : null}
              {r.notes.map((n, i) => <p key={i} className="mz-oplog__note"><Pieces of={n} /></p>)}
            </div>
          </li>
        ))}
      </ol>
    </section>
  ));
}
