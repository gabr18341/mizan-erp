import type { ReactNode } from "react";

export type Column<T> = {
  key: string;
  header: ReactNode;
  /** Name for the cell on a phone (cards show "label: value"). Defaults to the header when it is text. */
  mobileLabel?: string;
  /** `name` = the row's title (first, bold on a phone, no label); `num` = a figure; `actions` = row buttons (header is read by screen readers only). */
  kind?: "text" | "name" | "num" | "actions";
  /** Render the first cell of the row as a row header (<th scope="row">). */
  rowHeader?: boolean;
  /** Permission-based columns: when true the column is not rendered at all (header and cells), so its data never reaches the page. */
  hidden?: boolean;
  cell: (row: T, index: number) => ReactNode;
  cellTestId?: (row: T) => string | undefined;
  /** `bad` marks a cell with a problem (red). */
  cellTone?: (row: T) => "bad" | undefined;
};

/**
 * A data table that becomes a stack of cards on a phone (`cards`, default): columns are declared once, each cell carries its
 * header as its label. Use `cards={false}` for a grid that must stay a grid (prices by list). Wrapped so a wide table scrolls
 * instead of the page.
 */
export function DataTable<T>({ columns, rows, rowKey, rowState, rowAttrs, cards = true, dense = true, label }: {
  columns: Column<T>[];
  rows: T[];
  rowKey: (row: T) => string;
  /** `inactive` mutes the row; `bad` tints it. */
  rowState?: (row: T) => "inactive" | "bad" | undefined;
  rowAttrs?: (row: T) => { "data-testid"?: string; "data-bad"?: string };
  cards?: boolean;
  dense?: boolean;
  /** Accessible name of the table. */
  label?: string;
}) {
  const cols = columns.filter((c) => !c.hidden);
  const tableClass = ["mz-table", dense ? "mz-table--dense" : "", cards ? "mz-table--cards" : ""].filter(Boolean).join(" ");
  return (
    <div className="mz-table-wrap">
      <table className={tableClass} aria-label={label}>
        <thead>
          <tr>
            {cols.map((c) => (
              <th scope="col" key={c.key} className={c.kind === "num" ? "mz-num" : undefined}>
                {c.kind === "actions" ? <span className="mz-sr">{c.header}</span> : c.header}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((row, i) => {
            const state = rowState?.(row);
            return (
              <tr key={rowKey(row)} className={state === "inactive" ? "is-inactive" : state === "bad" ? "is-bad" : undefined} {...rowAttrs?.(row)}>
                {cols.map((c) => {
                  const tone = c.cellTone?.(row) === "bad" ? " mz-cell-bad" : "";
                  const testId = c.cellTestId?.(row);
                  const content = c.cell(row, i);
                  if (c.rowHeader) return <th scope="row" key={c.key} data-testid={testId}>{content}</th>;
                  const label = c.mobileLabel ?? (typeof c.header === "string" ? c.header : undefined);
                  const cls = (c.kind === "name" ? "mz-col-name" : c.kind === "num" ? "mz-num" : c.kind === "actions" ? "mz-actions-cell" : "") + tone;
                  return (
                    <td key={c.key} className={cls.trim() || undefined} data-label={c.kind === "name" ? undefined : label} data-testid={testId}>
                      {c.kind === "actions" ? <div className="mz-actions">{content}</div> : content}
                    </td>
                  );
                })}
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
