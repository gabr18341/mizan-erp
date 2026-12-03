import type { ReactNode } from "react";

export type TreeRow = { id: string; depth: number; label: ReactNode; /** Shown after the label, outside its emphasis (a status badge). */ after?: ReactNode; inactive?: boolean; actions?: ReactNode };

/** Indented rows (categories). Top-level rows are bold; `inactive` rows are muted. Indentation follows the reading direction. */
export function Tree({ rows }: { rows: TreeRow[] }) {
  return (
    <div>
      {rows.map((r) => (
        <div key={r.id} className={`mz-tree-row${r.inactive ? " is-inactive" : ""}`}>
          <span style={{ paddingInlineStart: `${r.depth * 20}px` }}>
            <span className={r.depth === 0 ? "mz-tree__group" : undefined}>{r.label}</span>
            {r.after ? <> {r.after}</> : null}
          </span>
          {r.actions ? <div className="mz-actions">{r.actions}</div> : null}
        </div>
      ))}
    </div>
  );
}
