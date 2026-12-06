import type { ReactNode } from "react";
import { DataTable } from "./DataTable";
import type { Column } from "./DataTable";

export type LedgerRow = { key: string; date: string; reference: ReactNode; description?: ReactNode; debit: string | null; credit: string | null; balance: string };

/**
 * An account statement (a customer's, a supplier's): date, document, description, debit, credit and the running balance, with the opening
 * balance as the first row and the totals and closing balance under it. Figures arrive formatted (src/lib/money). Cards on a phone.
 */
export function LedgerTable({ rows, opening, totals, labels, label }: {
  rows: LedgerRow[];
  opening: string;
  totals: { debit: string; credit: string; closing: string };
  labels: { date: string; reference: string; description: string; debit: string; credit: string; balance: string; opening: string; closing: string };
  label: string;
}) {
  const columns: Column<LedgerRow>[] = [
    { key: "date", header: labels.date, cell: (r) => <bdi dir="ltr">{r.date}</bdi> },
    { key: "reference", header: labels.reference, kind: "name", cell: (r) => r.reference },
    { key: "description", header: labels.description, cell: (r) => r.description ?? "" },
    { key: "debit", header: labels.debit, kind: "num", cell: (r) => (r.debit ? <bdi dir="ltr">{r.debit}</bdi> : "") },
    { key: "credit", header: labels.credit, kind: "num", cell: (r) => (r.credit ? <bdi dir="ltr">{r.credit}</bdi> : "") },
    { key: "balance", header: labels.balance, kind: "num", cell: (r) => <bdi dir="ltr">{r.balance}</bdi> },
  ];
  const all: LedgerRow[] = [{ key: "__opening", date: "", reference: labels.opening, debit: null, credit: null, balance: opening }, ...rows];
  return (
    <DataTable
      label={label}
      columns={columns}
      rows={all}
      rowKey={(r) => r.key}
      footer={{
        reference: labels.closing,
        debit: <bdi dir="ltr">{totals.debit}</bdi>,
        credit: <bdi dir="ltr">{totals.credit}</bdi>,
        balance: <bdi dir="ltr">{totals.closing}</bdi>,
      }}
    />
  );
}
