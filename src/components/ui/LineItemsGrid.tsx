import type { ReactNode } from "react";
import { Button } from "./Button";
import { DataTable } from "./DataTable";
import type { Column } from "./DataTable";
import { Stack } from "./layout";
import { SrOnly, Text } from "./text";

/**
 * The lines of a document (transfer, count, write-off, invoice): a DataTable of editable cells plus a remove button per line, an add
 * button, per-line errors under their line, and a totals row. Columns come from the caller (use CellInput, QuantityInput-like cells,
 * ItemPicker in a cell); the grid owns only the add/remove/total structure. Becomes cards on a phone.
 *
 * Keyboard: every cell is a native control, so Tab walks across a line and on to the next; Enter in a cell is left to the cell
 * (a scanner's Enter in ItemPicker never submits the form).
 */
export function LineItemsGrid<T>({ rows, rowKey, columns, onAdd, onRemove, addLabel, removeLabel, removeHeader, rowErrors, totals, emptyLabel, maxRows, disabled, label }: {
  rows: T[];
  rowKey: (row: T) => string;
  columns: Column<T>[];
  onAdd: () => void;
  onRemove: (row: T, index: number) => void;
  addLabel: string;
  /** Accessible name of the remove button of a line ("احذف سكر"). */
  removeLabel: (row: T, index: number) => string;
  /** Header of the last column (read by screen readers only). Defaults to the remove label of the first line. */
  removeHeader?: string;
  rowErrors?: (row: T, index: number) => string | undefined;
  /** Totals by column key, shown in a row under the lines. */
  totals?: Record<string, ReactNode>;
  emptyLabel?: string;
  maxRows?: number;
  disabled?: boolean;
  label?: string;
}) {
  const full = maxRows !== undefined && rows.length >= maxRows;
  const all: Column<T>[] = [
    ...columns,
    {
      key: "__remove",
      header: removeHeader ?? addLabel,
      kind: "actions",
      cell: (row, i) => (
        <Button variant="ghost" disabled={disabled} onClick={() => onRemove(row, i)}>
          ×<SrOnly>{removeLabel(row, i)}</SrOnly>
        </Button>
      ),
    },
  ];
  return (
    <Stack>
      {rows.length === 0 && emptyLabel ? <Text>{emptyLabel}</Text> : null}
      {rows.length > 0 ? <DataTable columns={all} rows={rows} rowKey={rowKey} rowError={rowErrors} footer={totals} cards label={label} /> : null}
      <div>
        <Button onClick={onAdd} disabled={disabled || full}>{addLabel}</Button>
      </div>
    </Stack>
  );
}
