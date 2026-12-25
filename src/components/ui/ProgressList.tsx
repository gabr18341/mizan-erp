import type { ReactNode } from "react";

export type ProgressRow = {
  id: string;
  /** Who it is (the row's name) and what he was given. */
  name: ReactNode; about?: ReactNode;
  /** Where it stands: a StatusBadge, and a line under it (when, and what it means). */
  state: ReactNode; note?: ReactNode;
  actions?: ReactNode;
  /** The actions ask a question now: they take the full width. */
  asking?: boolean;
  /** What the last action on this row answered, across its whole width. */
  below?: ReactNode;
};

/** People (or things) on their way to somewhere: one line for each with where it stands and what can be done. Stacked on a phone, three columns from a tablet up. */
export function ProgressList({ label, rows }: { label: string; rows: ProgressRow[] }) {
  return (
    <ul className="mz-people" aria-label={label}>
      {rows.map((r) => (
        <li key={r.id} className={r.asking ? "mz-person mz-person--asking" : "mz-person"}>
          <div className="mz-person__who"><span className="mz-person__name">{r.name}</span>{r.about ? <span className="mz-meta">{r.about}</span> : null}</div>
          <div className="mz-person__state"><span>{r.state}</span>{r.note ? <span className="mz-meta">{r.note}</span> : null}</div>
          {r.actions ? <div className="mz-person__acts">{r.actions}</div> : null}
          {r.below ? <div className="mz-person__below">{r.below}</div> : null}
        </li>
      ))}
    </ul>
  );
}
