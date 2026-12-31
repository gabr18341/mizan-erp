import type { NamedAr } from "./delivery";

/** A numbered receipt paper (T013): the goods of one purchase invoice that came into one warehouse. Quantities only: no price has a place on it. `immediate`: they came in with the invoice. */
export type ReceiptNote = {
  id: string; number: string; kind: "immediate" | "later"; status: "posted" | "reversed"; invoiceId: string; branchId: string; warehouseId: string; warehouse: NamedAr;
  noteDate: string; deliveredBy: string | null; notes: string | null; reverseDate: string | null; reverseReason: string | null;
};

/** A unit a line may be received in; `factor` = base units in one. */
export type ReceiptUnit = NamedAr & { unitId: string; factor: string; allowsFractions: boolean };
/** A line of a later purchase with something still to arrive; its quantities are in the invoice line's own unit, `remainingBase` in the item's base unit. */
export type ReceiptLine = NamedAr & {
  invoiceLineId: string; lineNo: number; itemId: string; code: string; unitId: string; units: ReceiptUnit[];
  ordered: string; received: string; short: string; remaining: string; remainingBase: string; trackBatches: boolean;
};
export type ReceiptWarehouse = NamedAr & { warehouseId: string; /** the first day a note may bear */ earliestDate: string | null; lines: ReceiptLine[] };
/** What receipt_load answers of a purchase: only the warehouses with something still to arrive. No price, no total: for everyone. */
export type ReceiptLoad = {
  invoiceId: string; number: string | null; status: string; receiptMode: string; invoiceDate: string | null; expectedDate: string | null; supplier: string; branchId: string;
  warehouses: ReceiptWarehouse[];
};

/** One line of «مشتريات لم تُستلم»: an invoice line with something still to arrive. `value` = what it holds on the account of goods on the way, only with inventory.cost.view. */
export type UnreceivedRow = NamedAr & {
  lineId: string; invoiceId: string; invoiceNumber: string; invoiceDate: string; expectedDate: string | null; days: number; supplier: string; itemId: string; code: string;
  warehouseId: string; warehouseAr: string; warehouseEn: string | null; unitAr: string; unitEn: string | null; ordered: string; received: string; short: string; remaining: string; value?: string;
};
export type UnreceivedList = { rows: UnreceivedRow[]; lines: number; invoices: number; value?: string; next: { date: string; line_id: string } | null };
export type UnreceivedFilters = { branchId?: string | null; warehouseId?: string; itemId?: string; supplierId?: string; minDays?: number; limit?: number; after?: unknown };

/** The note a request made, with what is in it (P2-20): another tab may have sent other quantities under the same id. No price. */
export type RequestNote = { id: string; label: string; status: string; goods: { nameAr: string; nameEn: string | null; qty: string; unitAr: string; unitEn: string | null }[] };
/** What the receiving form sends: one warehouse of one purchase. `by` = the member whose screen it was written on: it is never recorded in the name of another who signed in since. */
export type ReceiptNoteInput = {
  companyId: string; requestId: string; invoiceId: string; warehouseId: string; by?: string; noteDate?: string; deliveredBy?: string; notes?: string;
  lines: { invoiceLineId: string; unitId: string; qty: string; batchNo?: string; expiryDate?: string }[];
};
