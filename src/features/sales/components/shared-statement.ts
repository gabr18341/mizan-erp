// The public statement page (T7-C, share type customer_statement), pure: what public_document_view returns for a statement link, as the page
// shows it. It carries nothing the link does not: the customer is his name alone, a line is its date, its kind, its journal number and
// three amounts. Amounts are JSON numbers of numeric columns, formatted through their string form (no float arithmetic).
import { moneyOn } from "@/lib/print/money";
import type { SharedStatement } from "@/types/share";

/** The kinds of line the page names (the in-app statement's): any other source_type is «قيد». */
export const STATEMENT_SOURCES = ["sales_invoice", "sales_return", "voucher", "opening", "customer_opening", "other"] as const;
export type StatementSource = (typeof STATEMENT_SOURCES)[number];

const KNOWN = new Set<string>(STATEMENT_SOURCES);
export const statementSource = (s: string): StatementSource => (KNOWN.has(s) ? (s as StatementSource) : "other");

/** dd/mm/yyyy from an ISO date or timestamp; "" when there is none. */
export function statementDay(v: string | null | undefined): string {
  if (!v) return "";
  const [y, m, d] = v.slice(0, 10).split("-");
  return `${d}/${m}/${y}`;
}

export type StatementRow = { key: string; date: string; source: StatementSource; number: string; debit: string | null; credit: string | null; balance: string };

export type StatementViewModel = {
  customer: string;
  /** the day the statement is true for (dd/mm/yyyy): it is frozen, not live */
  asOf: string;
  from: string;
  to: string;
  /** the creator saw only some branches: the page says this is part of the account */
  branchScoped: boolean;
  /** more than 2000 lines: only the first are here */
  truncated: boolean;
  opening: string;
  closing: string;
  debitTotal: string;
  creditTotal: string;
  rows: StatementRow[];
};

/** `en`: an English page (the currency's code; the Arabic form otherwise, also on a page in both languages). */
export function statementViewModel(doc: SharedStatement, en = false): StatementViewModel {
  const d = doc.document;
  const money = (v: number) => moneyOn(en)(v, d.currency);
  return {
    customer: doc.customer.name,
    asOf: statementDay(d.as_of),
    from: statementDay(d.from),
    to: statementDay(d.to),
    branchScoped: d.branch_scoped === true,
    truncated: d.truncated === true,
    opening: money(d.opening_balance),
    closing: money(d.closing_balance),
    debitTotal: money(d.debit_total),
    creditTotal: money(d.credit_total),
    rows: doc.lines.map((l, i) => ({
      key: String(i), date: statementDay(l.date), source: statementSource(l.source_type), number: l.number,
      debit: Number(l.debit) > 0 ? money(l.debit) : null, credit: Number(l.credit) > 0 ? money(l.credit) : null, balance: money(l.balance),
    })),
  };
}
