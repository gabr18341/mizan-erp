// T013 PR 5b: what a shipment cost (report_import_costs) and the import expenses (report_import_expenses). Every amount is in pounds and is cost: read with the cost view alone.
import type { Currency } from "./purchases";

/** An account of import expenses, as its names are in both languages. */
export type KindName = { code: string; nameAr: string; nameEn: string | null };
/** A share of a distributed expense on a line; `accountId` null: of a branch this member cannot reach. */
export type CostShare = { accountId: string | null; amount: number };
export type CostLine = {
  id: string; lineNo: number; itemId: string; code: string; nameAr: string; nameEn: string | null; /** the unit of the invoice's line; every quantity is in it */ unit: string;
  ordered: number; received: number; short: number; open: number; returned: number; /** still ours or sold by us: awaited and arrived, less what went back */ kept: number;
  goods: number; extra: number; shares: CostShare[];
  /** the freight of lost goods that moved here (above 0) or away from here */ fromLost: number;
  /** left by a claim, by a price credit, back to the supplier: each at or below 0 */ claimed: number; credit: number; left: number;
  total: number; onTheWay: number; /** of this shipment's goods; null: nothing kept */ unitCost: number | null;
};
export type CostSums = {
  goods: number; extra: number; distributed: number; all: number; kept: number; /** a part of `kept` */ onTheWay: number;
  claimsOpen: number; claimsAccepted: number; /** a part of `lost` */ claimsRefused: number; lost: number; credit: number; returned: number; /** may be below 0 */ cents: number;
};
export type ImportCosts = {
  invoice: { id: string; number: string; date: string; currency: Currency; exchangeRate: number; total: number; isImport: boolean; incoterm: string | null; branchId: string; supplier: { id: string; name: string }; receiptStatus: "none" | "partial" | "done" };
  /** by kind; `name` null: of a branch this member cannot reach. `pct` of the goods' value at the invoice */
  kinds: { accountId: string | null; name: KindName | null; amount: number; pct: number | null }[];
  lines: CostLine[]; sums: CostSums;
};

export const IMPORT_GROUPS = ["kind", "supplier", "invoice", "month"] as const;
export type ImportGroup = (typeof IMPORT_GROUPS)[number];
export const IMPORT_STATES = ["all", "open", "distributed"] as const;
export type ImportState = (typeof IMPORT_STATES)[number];
export type ImportAmounts = { count: number; amount: number; distributed: number; remaining: number };
/** `key`: the id of the kind, supplier or shipment, or the month; "none": without one; "hidden": shipments of branches this member cannot reach, all of them */
export type ImportGroupRow = ImportAmounts & { key: string; name: KindName | string | null };
export type ImportExpenseRow = {
  journalLineId: string; entryId: string; /** the entry's */ number: string; /** of the voucher or the bill; a journal has none */ documentNumber: string | null; sourceType: string; sourceId: string; date: string; kind: KindName;
  supplier: { id: string; name: string } | null; currency: string; amountCurrency: number; amount: number; distributed: number; remaining: number;
  /** its part on each shipment; `id` null: one this member cannot reach */ invoices: { id: string | null; number: string | null; amount: number }[];
};
export type ImportExpensesReport = { totals: ImportAmounts; groups: ImportGroupRow[]; rows: ImportExpenseRow[] };
