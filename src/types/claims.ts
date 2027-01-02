import type { Currency } from "./purchases";

// T013 PR 3: what was bought and will not come, claimed from the supplier. Amounts are in the invoice's currency.
export type ClaimReason = "missing" | "damaged";
export type ClaimStatus = "open" | "settled" | "cancelled";
export type ClaimLine = { lineNo: number; itemId: string; itemName: string; unitName: string; qty: number; reason: ClaimReason; net: number; tax: number };
export type ClaimSettlement = {
  id: string; lineNo: number; outcome: "accepted" | "rejected"; date: string; amount: number; tax: number; supplierRef: string | null; cancelled: boolean;
  /** the credit note of an acceptance */
  returnId: string | null; returnNumber: string | null;
  /** of the amount, the freight and expenses (T013 PR 5a) */ freight: number;
};
export type ClaimRow = {
  id: string; number: string; status: ClaimStatus; branchId: string; supplierId: string; supplierName: string; invoiceId: string; invoiceNumber: string | null;
  date: string; currency: Currency;
  /** without tax; the tax beside it */
  amount: number; tax: number; open: number; openTax: number;
  /** of the amount, and of what is open, the freight and expenses of the lost goods (T013 PR 5a) */
  freight: number; openFreight: number;
  /** the last settlement in force: the one that can be cancelled */
  lastSettlement: { id: string; outcome: "accepted" | "rejected"; amount: number; /** its tax: beside the amount, inside the credit note's total */ tax: number } | null;
  /** the ids of the requests that made it, answered it and cancelled any of that: a press whose answer was lost finds itself here */
  requests: string[];
};
export type ClaimDetail = ClaimRow & { notes: string | null; cancelReason: string | null; cancelDate: string | null; lines: ClaimLine[]; settlements: ClaimSettlement[] };
/** Claims shown, and how many there are; what is still open of ALL of them by supplier and currency (`supplier:currency`), before tax and its tax. */
export type ClaimList = { rows: ClaimRow[]; total: number; open: Record<string, { amount: string; tax: string }> };
/** An invoice line with something still to come, as the form that closes the rest shows it. */
export type ClaimableLine = { lineId: string; itemName: string; unitId: string; unitName: string; open: number } & Partial<ClaimFigures>;
/** Of an import: what its line still carries of distributed expenses (SDG), and what its goods are worth. Text, as the database holds them; quantities in the base unit. */
export type ClaimFigures = { expenseTransit: string; factor: string; /** still awaited */ baseOpen: string; /** bought */ ordered: string; /** returned or claimed before */ taken: string; /** in the invoice's currency */ net: string };
/** Of its invoice: the rate its freight is asked at, whether its terms are CIF, and the price credits that no return or claim has taken off yet, on what is held of it still. */
export type ClaimImport = { rate: string; cif: boolean; credit: { left: string; held: string } | null; /** some of a line that has nothing left to come is still ours: that line is not among the dialog's */ kept: boolean };
