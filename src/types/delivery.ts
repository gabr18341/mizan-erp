// View models of the deliveries (T012): what is left of an invoice delivered later, its numbered notes, and the report «مبيعات لم تُسلَّم». Quantities only:
// the RPCs give no price, no total and no cost, and the amount still owed is said to nobody here (only that something is unpaid).
import type { DeliveryState } from "./sales";

export type NamedAr = { nameAr: string; nameEn: string | null };
export type DeliveryBatch = { batchId: string; batchNo: string | null; expiryDate: string | null; /** base unit */ onHand: string };
/** A line with something left to deliver; its quantities are in the line's own unit. */
export type DeliveryLine = NamedAr & {
  invoiceLineId: string; lineNo: number; itemId: string; code: string; unitAr: string; unitEn: string | null; factor: string;
  sold: string; delivered: string; cancelled: string; remaining: string; trackBatches: boolean; /** base unit, in the line's warehouse */ onHand: string; batches: DeliveryBatch[];
};
export type DeliveryWarehouse = NamedAr & { warehouseId: string; lines: DeliveryLine[] };
/** What delivery_load answers of an invoice: only the warehouses with something left. */
export type DeliveryLoad = {
  invoiceId: string; number: string | null; invoiceDate: string | null; status: string; deliveryMode: string; branchId: string; customer: string;
  deliveryStatus: DeliveryState["status"] | null; unpaid: boolean; warehouses: DeliveryWarehouse[];
};

/** One line of the report: an invoice line with something left. */
export type UndeliveredRow = NamedAr & {
  lineId: string; invoiceId: string; invoiceNumber: string; invoiceDate: string; days: number; customerId: string; customer: string; itemId: string; code: string;
  warehouseId: string; warehouseAr: string; warehouseEn: string | null; unitAr: string; unitEn: string | null; sold: string; delivered: string; cancelled: string; remaining: string;
};
export type UndeliveredList = { rows: UndeliveredRow[]; lines: number; invoices: number; next: { date: string; line_id: string } | null };
export type UndeliveredFilters = { branchId?: string | null; warehouseId?: string; itemId?: string; customerId?: string; minDays?: number; limit?: number; after?: unknown };

/** A note's own record (the goods are its slip's): read under RLS. */
export type DeliveryNote = {
  id: string; number: string; kind: "immediate" | "later"; status: "posted" | "reversed"; invoiceId: string; branchId: string; warehouseId: string; warehouse: NamedAr;
  noteDate: string; receiverName: string | null; notes: string | null; createdBy: string | null; reverseDate: string | null; reverseReason: string | null; reversedBy: string | null;
};

/** What the delivery form sends: one warehouse of one invoice. */
export type DeliveryNoteInput = {
  companyId: string; requestId: string; invoiceId: string; warehouseId: string; noteDate?: string; receiverName?: string; notes?: string;
  lines: { invoiceLineId: string; qty: string; /** absent = the earliest expiry first */ batches?: { batchId: string; qty: string }[] }[];
};
