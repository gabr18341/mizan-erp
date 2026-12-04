import { Fragment, useId } from "react";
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
  /** In an `editable` table: the floor of the box in this column from 1024px (rem, on the box): `s` a number or code, `m` a short
   *  select, `l` a select with words or a number with its unit name, `xl` the batch select, `date` a date and its picker,
   *  `qty` a quantity over its unit select. Values in src/styles/app.css (R48). */
  size?: "s" | "m" | "l" | "xl" | "date" | "qty";
  /** Shown only in the phone's cards (a line's title such as «السطر 3»), not as a column on wider screens. */
  mobileOnly?: boolean;
};

/**
 * A data table that becomes a stack of cards on a phone (`cards`, default): columns are declared once, each cell carries its
 * header as its label. Use `cards={false}` for a grid that must stay a grid (prices by list). Wrapped so a wide table scrolls
 * instead of the page.
 */
/** Row errors come with the one alert that announces how many rows have one (useUiMessages().tableErrors, Arabic plurals). */
type RowErrors<T> =
  | { rowError?: undefined; errorSummary?: undefined }
  | {
      /** A problem with one row, shown under it and announced (a line of a document). */
      rowError: (row: T, index: number) => string | undefined;
      errorSummary: (count: number) => string;
    };

export function DataTable<T>({ columns, rows, rowKey, rowState, rowAttrs, rowError, footer, cards = true, dense = true, label, errorSummary, editable, gridFrom = "lg" }: RowErrors<T> & {
  columns: Column<T>[];
  rows: T[];
  rowKey: (row: T) => string;
  /** `inactive` mutes the row; `bad` tints it. */
  rowState?: (row: T) => "inactive" | "bad" | undefined;
  rowAttrs?: (row: T) => { "data-testid"?: string; "data-bad"?: string };
  /** Totals, by column key: a row under the table. Columns that are `hidden` are left out here too. */
  footer?: Record<string, ReactNode>;
  cards?: boolean;
  dense?: boolean;
  /** Accessible name of the table. */
  label?: string;
  /** Cells hold inputs (a document's lines): every box keeps its own floor (the column's `size`), and the table is a grid only from
   *  `gridFrom`, where those floors fit, with cards below it, so it never scrolls sideways (I-8, R48). */
  editable?: boolean;
  /** An editable table is a grid from this width up and cards below it: md 1024, lg 1280 (default), xl 1440.
   *  Choose the width at which every column's floor fits (R48). */
  gridFrom?: "md" | "lg" | "xl";
}) {
  const errorCount = rowError ? rows.filter((r, i) => rowError(r, i)).length : 0;
  const errPrefix = useId();
  const cols = columns.filter((c) => !c.hidden);
  const tableClass = ["mz-table", dense ? "mz-table--dense" : "", cards ? "mz-table--cards" : "", editable ? `mz-table--edit mz-table--grid-${gridFrom}` : ""].filter(Boolean).join(" ");
  return (
    <div className="mz-table-wrap">
      {errorCount > 0 && errorSummary ? <p className="mz-sr" role="alert">{errorSummary(errorCount)}</p> : null}
      <table className={tableClass} aria-label={label}>
        <thead>
          <tr>
            {cols.map((c) => (
              <th scope="col" key={c.key} className={[c.kind === "num" ? "mz-num" : "", c.size ? `mz-col--${c.size}` : "", c.mobileOnly ? "mz-col-mobile" : ""].filter(Boolean).join(" ") || undefined}>
                {c.kind === "actions" ? <span className="mz-sr">{c.header}</span> : c.header}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((row, i) => {
            const state = rowState?.(row);
            const error = rowError?.(row, i);
            return (
              <Fragment key={rowKey(row)}>
              <tr className={state === "inactive" ? "is-inactive" : state === "bad" ? "is-bad" : undefined} aria-describedby={error ? `${errPrefix}-${i}` : undefined} {...rowAttrs?.(row)}>
                {cols.map((c) => {
                  const tone = c.cellTone?.(row) === "bad" ? " mz-cell-bad" : "";
                  const testId = c.cellTestId?.(row);
                  const content = c.cell(row, i);
                  if (c.rowHeader) return <th scope="row" key={c.key} data-testid={testId}>{content}</th>;
                  const label = c.mobileLabel ?? (typeof c.header === "string" ? c.header : undefined);
                  const cls = (c.kind === "name" ? "mz-col-name" : c.kind === "num" ? "mz-num" : c.kind === "actions" ? "mz-actions-cell" : "") + (c.size ? ` mz-col--${c.size}` : "") + (c.mobileOnly ? " mz-col-mobile" : "") + tone;
                  return (
                    <td key={c.key} className={cls.trim() || undefined} data-label={c.kind === "name" || c.kind === "actions" ? undefined : label} data-testid={testId}>
                      {c.kind === "actions" ? <div className="mz-actions">{content}</div> : content}
                    </td>
                  );
                })}
              </tr>
              {error ? (
                <tr className="mz-table__error"><td colSpan={cols.length} id={`${errPrefix}-${i}`}>{error}</td></tr>
              ) : null}
              </Fragment>
            );
          })}
        </tbody>
        {footer ? (
          <tfoot className="mz-table__foot">
            <tr className="mz-table__total">
              {cols.map((c, ci) => {
                const content = footer[c.key];
                const cls = c.kind === "num" ? "mz-num" : undefined;
                return ci === 0 ? <th scope="row" key={c.key}>{content}</th> : <td key={c.key} className={cls} data-label={c.kind === "actions" || content === undefined || content === null || content === "" ? undefined : c.mobileLabel ?? (typeof c.header === "string" ? c.header : undefined)}>{content}</td>;
              })}
            </tr>
          </tfoot>
        ) : null}
      </table>
    </div>
  );
}
