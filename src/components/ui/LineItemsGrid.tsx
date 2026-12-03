"use client";

import { useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Button } from "./Button";
import { DataTable } from "./DataTable";
import type { Column } from "./DataTable";
import { focusAfterRemove } from "./line-grid-model";
import { Stack } from "./layout";
import { SrOnly, Text } from "./text";

const FOCUSABLE = "input:not([disabled]), select:not([disabled]), textarea:not([disabled]), button:not([disabled])";

/**
 * The lines of a document (transfer, count, write-off, invoice): a DataTable of editable cells plus a remove button per line, an add
 * button, per-line errors under their line, and a totals row. Columns come from the caller (use CellInput, QuantityInput-like cells,
 * ItemPicker in a cell); the grid owns only the add/remove/total structure. Becomes cards on a phone.
 *
 * Keyboard: every cell is a native control, so Tab walks across a line and on to the next; Enter in a cell is left to the cell
 * (a scanner's Enter in ItemPicker never submits the form). Focus follows the action: a new line puts focus on its first control,
 * removing a line puts it on the line that took its place (or the add button when none is left), and a polite live region says what
 * happened (useUiMessages().lineAdded). Totals: use sumDecimal from "@/lib/money/decimal-sum", never float arithmetic.
 */
export function LineItemsGrid<T>({ rows, rowKey, columns, onAdd, onRemove, addLabel, removeLabel, removeHeader, rowErrors, totals, emptyLabel, maxRows, disabled, label, addedMessage, removedMessage, errorSummary }: {
  rows: T[];
  rowKey: (row: T) => string;
  columns: Column<T>[];
  onAdd: () => void;
  onRemove: (row: T, index: number) => void;
  addLabel: string;
  /** Accessible name of the remove button of a line ("احذف سكر"). */
  removeLabel: (row: T, index: number) => string;
  /** Header of the last column (read by screen readers only), e.g. "حذف". */
  removeHeader: string;
  rowErrors?: (row: T, index: number) => string | undefined;
  /** Totals by column key, shown in a row under the lines. */
  totals?: Record<string, ReactNode>;
  emptyLabel?: string;
  maxRows?: number;
  disabled?: boolean;
  label?: string;
  /** Announced after a line is added (given the new count): useUiMessages().lineAdded. */
  addedMessage: (count: number) => string;
  /** Announced after a line is removed (given the remaining count): useUiMessages().lineRemoved. */
  removedMessage: (count: number) => string;
  /** The one alert that announces line errors: useUiMessages().tableErrors. */
  errorSummary: (count: number) => string;
}) {
  const full = maxRows !== undefined && rows.length >= maxRows;
  const root = useRef<HTMLDivElement>(null);
  const addBox = useRef<HTMLDivElement>(null);
  const pending = useRef<{ kind: "add" | "remove"; index: number; count: number } | null>(null);
  const [announcement, setAnnouncement] = useState("");

  useEffect(() => {
    const p = pending.current;
    if (!p || rows.length === p.count) return;
    pending.current = null;
    const lines = Array.from(root.current?.querySelectorAll<HTMLTableRowElement>("tbody tr:not(.mz-table__error)") ?? []);
    if (p.kind === "add") {
      lines[lines.length - 1]?.querySelector<HTMLElement>(FOCUSABLE)?.focus();
      setAnnouncement(addedMessage(rows.length));
    } else {
      const target = focusAfterRemove(p.index, rows.length);
      if (target === "add") addBox.current?.querySelector<HTMLElement>("button")?.focus();
      else lines[target]?.querySelector<HTMLElement>(FOCUSABLE)?.focus();
      setAnnouncement(removedMessage(rows.length));
    }
  }, [rows.length, addedMessage, removedMessage]);

  const all: Column<T>[] = [
    ...columns,
    {
      key: "__remove",
      header: removeHeader,
      kind: "actions",
      cell: (row, i) => (
        <Button variant="ghost" disabled={disabled} onClick={() => { pending.current = { kind: "remove", index: i, count: rows.length }; onRemove(row, i); }}>
          ×<SrOnly>{removeLabel(row, i)}</SrOnly>
        </Button>
      ),
    },
  ];
  return (
    <div ref={root}>
      <Stack>
        {rows.length === 0 && emptyLabel ? <Text>{emptyLabel}</Text> : null}
        {rows.length === 0 ? null : rowErrors ? (
          <DataTable columns={all} rows={rows} rowKey={rowKey} rowError={rowErrors} errorSummary={errorSummary} footer={totals} cards label={label} />
        ) : (
          <DataTable columns={all} rows={rows} rowKey={rowKey} footer={totals} cards label={label} />
        )}
        <div ref={addBox}>
          <Button onClick={() => { pending.current = { kind: "add", index: rows.length, count: rows.length }; onAdd(); }} disabled={disabled || full}>{addLabel}</Button>
        </div>
        <div className="mz-sr" role="status" aria-live="polite">{announcement}</div>
      </Stack>
    </div>
  );
}
