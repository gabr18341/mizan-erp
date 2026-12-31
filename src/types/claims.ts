import type { Currency } from "./purchases";

// T013 PR 3: what was bought and will not come, claimed from the supplier. Amounts are in the invoice's currency.
export type ClaimReason = "missing" | "damaged";
export type ClaimStatus = "open" | "settled" | "cancelled";
export type ClaimLine = { lineNo: number; itemId: string; itemName: string; unitName: string; qty: number; reason: ClaimReason; net: number; tax: number };
export type ClaimSettlement = {
  id: string; lineNo: number; outcome: "accepted" | "rejected"; date: string; amount: number; tax: number; supplierRef: string | null; cancelled: boolean;
  /** the credit note of an acceptance */
  returnId: string | null; returnNumber: string | null;
};
export type ClaimRow = {
  id: string; number: string; status: ClaimStatus; branchId: string; supplierId: string; supplierName: string; invoiceId: string; invoiceNumber: string | null;
  date: string; currency: Currency;
  /** without tax; the tax beside it */
  amount: number; tax: number; open: number; openTax: number;
  /** the last settlement in force: the one that can be cancelled */
  lastSettlement: { id: string; outcome: "accepted" | "rejected"; amount: number } | null;
};
export type ClaimDetail = ClaimRow & { notes: string | null; cancelReason: string | null; cancelDate: string | null; lines: ClaimLine[]; settlements: ClaimSettlement[] };
/** An invoice line with something still to come, as the form that closes the rest shows it. */
export type ClaimableLine = { lineId: string; itemName: string; unitId: string; unitName: string; open: number };
