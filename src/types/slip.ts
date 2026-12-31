// View models of the stock slips (الأذون المخزنية, T011): the moves of one document in one warehouse in one direction, as report_stock_slips
// answers them. A `value` exists ONLY when the member holds inventory.cost.view: the RPC leaves the key out otherwise, and so does the reader
// (features/inventory/slip-read.ts).

/** What a slip comes from; the values of the RPC's `source`, in the order the filter lists them. `other` = a source this version does not know. */
export const SLIP_SOURCES = ["sales_invoice", "pos", "sales_return", "purchase_invoice", "purchase_return", "stock_transfer", "stock_count", "write_off", "opening",
  "manual_issue", "manual_receipt", "delivery_note", "receipt_note", "other"] as const;
export type SlipSource = (typeof SLIP_SOURCES)[number];
export const SLIP_DIRECTIONS = ["in", "out"] as const;
export type SlipDirection = (typeof SLIP_DIRECTIONS)[number];

/** What names one slip: its document (source_type and id as stock_moves keeps them, or a POS shift), its warehouse and its direction. */
export type SlipKey = { sourceType: string; sourceId: string; warehouseId: string; direction: SlipDirection };

export type SlipLine = {
  key: string; itemId: string; code: string; nameAr: string; nameEn: string | null; batchNo: string | null; expiryDate: string | null;
  /** in the unit of the document's line when it is whole in it, else in the base unit */
  qty: string; unitAr: string; unitEn: string | null; baseQty: string; baseUnitAr: string; baseUnitEn: string | null;
  /** a line of a delivery note (T012) or of a later purchase's receipt note (T013): what was left of the invoice line after it, in the line's unit */
  remaining?: string;
  value?: string;
};
export type SlipRow = SlipKey & {
  /** the slip's name in an address (lib/inventory/slips slipId) */
  id: string;
  at: string; source: SlipSource;
  /** it undoes an earlier slip: a cancelled document, a reversed write-off, an undone opening stock */
  reversal: boolean;
  /** its document was cancelled, reversed or undone since: this slip is not in force */
  cancelled: boolean;
  number: string | null; docDate: string | null;
  warehouseNameAr: string; warehouseNameEn: string | null; branchId: string;
  items: number; documents: number;
  /** who recorded it; null when several did (`users`) or nobody is known */
  createdBy: string | null; users: number;
  party: { kind: "customer" | "supplier" | "warehouse"; nameAr: string; nameEn: string | null } | null;
  /** the sales of one POS shift as one slip */
  /** the times and the cashier only for who reads shifts or keeps stock */
  shift: { terminalCode: string | null; openedAt: string | null; closedAt: string | null; cashierId: string | null } | null;
  /** the numbered delivery note this slip is, or the one an invoice that delivered at once was given (T012) */
  note?: { id: string; number: string; kind: "immediate" | "later"; invoiceId: string; invoiceNumber: string | null; receiverName: string | null } | null;
  value?: string; lines?: SlipLine[];
};
export type SlipList = { rows: SlipRow[]; from: string | null; to: string | null; costVisible: boolean; next: unknown | null;
  /** a part of a number matches more documents than were read: only the newest are here */
  numberCut: boolean };
/** The filters of a read, as the service sends them (the RPC's names). */
export type SlipFilters = {
  branchId?: string | null; warehouseId?: string; itemId?: string; from?: string; to?: string; source?: SlipSource; direction?: SlipDirection; userId?: string; number?: string;
  sourceId?: string; sourceType?: string; shiftId?: string; lines?: boolean; limit?: number; after?: unknown;
};
