// View models of the stock documents (T003 Task 9b): opening stock, transfers, counts, write-offs. Quantities travel as decimal
// strings exactly as the tables hold them. NO type here has a cost field: the document screens never read cost tables
// (stock_transfer_line_costs, stock_adjustment_line_costs, stock_move_costs, item_costs), so cost cannot reach any member's page.
// The one figure of value is the opening stock apply result (`value`), returned by the RPC only to a member who holds inventory.cost.view.

/** branchName / branchNameEn: given by stock_transfer_destinations (O21) for a warehouse of a branch the member does not cover. */
export type WarehouseOption = { id: string; code: string; nameAr: string; nameEn: string | null; /** T009: printed on its transfers */ address?: string; branchId: string; branchName?: string; branchNameEn?: string | null; /** false only on lists read with the inactive ones (report filters) */ isActive?: boolean; /** the branch's default sales warehouse (present only when true) */ isDefaultSales?: true };

/** A person in a document's history: the user id of the action, shown as their e-mail (or the role when there is none). */
export type Person = { userId: string; memberId: string; email: string | null; role: string };

export type ApproverOption = { memberId: string; email: string | null; role: string };

/** The caller's own membership: who they are (maker-checker decisions are hints; the RPC decides). */
export type Me = { userId: string; memberId: string; role: string };

export type BatchOption = { id: string; batchNo: string; expiryDate: string | null; qty: string | null };

/** What a line needs to know about an item after it is picked (route /api/inventory/item-stock). Quantities only. */
export type ItemStock = { itemId: string; trackBatches: boolean; baseUnitId: string; batches: BatchOption[] };

export type ItemRef = { id: string; code: string; nameAr: string; nameEn: string | null; baseUnitId: string; trackBatches: boolean; isWeighed: boolean;
  /** T009, for a transfer's paper: per base unit */
  weightKg?: string | null; volumeM3?: string | null };
export type UnitRef = { id: string; nameAr: string; nameEn: string | null; allowsFractions?: boolean };

// ---------------------------------------------------------------- transfers
export type TransferStatus = "draft" | "sent" | "received" | "cancelled";

export type TransferRow = {
  id: string; number: string; status: TransferStatus;
  sourceWarehouseId: string; destWarehouseId: string; sourceBranchId: string; destBranchId: string;
  createdAt: string; sentAt: string | null; receivedAt: string | null; cancelledAt: string | null;
  /** The document date = the SEND date (yyyy-mm-dd, company calendar); null on a draft saved without one. createdAt / sentAt stay the real moments. */
  docDate: string | null;
  /** The receipt's own date; null until received (and for a receipt made before the column existed it is the day of receivedAt). */
  receiveDate: string | null;
};

export type TransferLine = {
  id: string; lineNo: number; itemId: string; unitId: string; factor: string; qty: string; baseQty: string;
  batchId: string | null; note: string | null; qtyReceived: string | null; receiveNote: string | null;
};

export type TransferDetail = TransferRow & {
  note: string | null; autoReceive: boolean;
  createdBy: string | null; sentBy: string | null; receivedBy: string | null; cancelledBy: string | null; cancelReason: string | null;
  shortageApprovedBy: string | null;
  /** When the transfer last changed: a send carries it so a draft saved meanwhile in another session is refused (m-e). */
  updatedAt: string;
  lines: TransferLine[];
};

// ---------------------------------------------------------------- counts
export type CountStatus = "in_progress" | "submitted" | "posted" | "cancelled";
export type CountScope = { kind: "all" } | { kind: "category"; categoryId: string } | { kind: "items"; itemIds: string[] };

export type CountRow = {
  id: string; number: string; status: CountStatus; warehouseId: string; branchId: string; scope: CountScope;
  startedAt: string; postedAt: string | null; cancelledAt: string | null;
};

export type CountLine = {
  id: string; lineNo: number; itemId: string; batchId: string | null;
  /** Base unit. Only read for a count that is waiting for review or posted (the counters count blind). */
  bookQty?: string;
  countedQty: string | null; movesAfterQty: string | null; diffQty: string | null;
};

/** What the post of a submitted count will do (stock_count_review), per counted line; base unit. */
export type CountReviewLine = { lineId: string; /** the book now */ currentQty: string; /** what moved after this line was counted */ afterQty: string;
  /** cancellations and reversals made after it was counted, of moves the counter had seen: corrections of the record, not in afterQty */ correctedMoves: number; correctedQty: string; diffQty: string; /** the balance the post leaves */ finalQty: string };
/** What to know before the post: the tills that sell from the warehouse. Only for who may post. */
export type CountTillWarning =
  | { code: "TILL_NOT_SYNCED"; tills: { code: string; name: string; lastSyncAt: string | null }[] }
  | { code: "TILL_SALES_WAITING"; count: number; numbers: string[] };
export type CountReview = { lines: CountReviewLine[]; warnings: CountTillWarning[] };
/** A posted count that till sales made before the counting reached afterwards (stock_count_late_sales). */
export type LateCount = { countId: string; number: string; warehouseId: string; branchId: string; sales: number; soldFrom: string; soldTo: string; items: { itemId: string; qty: string }[] };

export type CountDetail = CountRow & {
  note: string | null; startedBy: string | null; submittedAt: string | null; submittedBy: string | null; postedBy: string | null;
  cancelledBy: string | null; cancelReason: string | null;
  lines: CountLine[];
};

// ---------------------------------------------------------------- write-offs
export type AdjustmentStatus = "draft" | "posted" | "cancelled" | "reversed";
export type AdjustmentReason = "expired" | "damaged" | "lost" | "other";
export const ADJUSTMENT_REASONS: AdjustmentReason[] = ["expired", "damaged", "lost", "other"];

export type AdjustmentRow = {
  id: string; number: string; kind: "write_off" | "reversal"; status: AdjustmentStatus; warehouseId: string; branchId: string;
  reason: AdjustmentReason; createdAt: string; postedAt: string | null;
  /** The document date (yyyy-mm-dd, company calendar); null on a draft saved without one (it posts on the day it is posted). */
  docDate: string | null;
};

export type AdjustmentLine = {
  id: string; lineNo: number; itemId: string; unitId: string; factor: string; qty: string; baseQty: string; batchId: string | null;
  reason: AdjustmentReason; note: string | null;
};

export type AdjustmentDetail = AdjustmentRow & {
  note: string | null;
  /** Read in the SAME read as the lines: the version an approval is asked for (post-v<n>). */
  version: number;
  makers: string[]; createdBy: string | null; updatedBy: string | null; postedBy: string | null;
  approvedBy: string | null; selfApproved: boolean;
  cancelledAt: string | null; cancelledBy: string | null; cancelReason: string | null;
  reversesId: string | null; reversedById: string | null; reversesNumber: string | null; reversedByNumber: string | null;
  /** When and by whom the reversal document was made (the original's timeline). */
  reversedAt: string | null; reversedBy: string | null;
  lines: AdjustmentLine[];
};

// ---------------------------------------------------------------- opening stock
export type OpeningStatus = "posted" | "undone";

export type OpeningRow = {
  id: string; status: OpeningStatus; entryDate: string; rowCount: number; createdAt: string; createdBy: string | null;
  undoneAt: string | null; undoneBy: string | null; undoneReason: string | null; branchIds: string[];
};

/** One move of an opening document (quantities only, base unit). */
export type OpeningMove = { id: string; warehouseId: string; itemId: string; batchId: string | null; qty: string };

export type OpeningDetail = OpeningRow & { moves: OpeningMove[] };

/** A row as typed on the opening stock screen, sent as the RPC's row keys. */
export type OpeningRowInput = {
  warehouse_code: string; item_code: string; unit: string; qty: string; unit_cost: string; batch_no?: string; expiry_date?: string;
};

/** Lookup tables a document screen renders names from (items, units, batches, warehouses of the lines). */
export type DocNames = {
  items: Record<string, ItemRef>;
  units: Record<string, UnitRef>;
  batches: Record<string, { batchNo: string; expiryDate: string | null }>;
  warehouses: Record<string, WarehouseOption>;
  people: Record<string, Person>;
};
