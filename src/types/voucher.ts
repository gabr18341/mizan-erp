// View models of the manual stock vouchers (إذن صرف / إذن إضافة, side task SV). Quantities and ids as the RPCs return them (decimal
// strings). Cost keys exist ONLY when the member holds inventory.cost.view: the RPCs leave them out otherwise, and so do these types'
// readers (voucher-read.ts), so a cost can never be shown to a member who may not see it.

export const VOUCHER_DIRECTIONS = ["issue", "receipt"] as const;
export type VoucherDirection = (typeof VOUCHER_DIRECTIONS)[number];
export type VoucherStatus = "draft" | "posted" | "cancelled";

export type VoucherRow = {
  id: string; number: string; direction: VoucherDirection; status: VoucherStatus;
  warehouseId: string; warehouseCode: string; warehouseNameAr: string; branchId: string; branchNameAr: string;
  reasonId: string; reasonNameAr: string; reasonNameEn: string | null; note: string | null; lines: number;
  createdAt: string; createdBy: string | null; postedAt: string | null; postedBy: string | null; cancelledAt: string | null;
  /** The document date (yyyy-mm-dd, company calendar); null on a draft saved without one. createdAt / postedAt stay the real moments. */
  docDate: string | null;
  /** posted vouchers, only with inventory.cost.view */
  totalCost?: string | null;
};
export type VoucherList = { rows: VoucherRow[]; hasMore: boolean; costVisible: boolean };

export type VoucherLineBatch = { batchId: string; batchNo: string; expiryDate: string | null; baseQty: string };
export type VoucherLine = {
  lineId: string; lineNo: number; itemId: string; itemCode: string; itemNameAr: string; unitId: string; unitNameAr: string; factor: string; qty: string; baseQty: string;
  batchId: string | null; batchNo: string | null; expiryDate: string | null; note: string | null; batches: VoucherLineBatch[];
  /** receipt lines: the item has a known cost (a flag, never an amount) */
  costKnown?: boolean;
  /** cost holders only: the explicit cost per ENTERED unit (null = the average is used) and, once posted, the line's cost */
  unitCost?: string | null; costAmount?: string | null;
};
export type VoucherDetail = {
  id: string; number: string; direction: VoucherDirection; status: VoucherStatus;
  warehouseId: string; warehouseCode: string; warehouseNameAr: string; branchId: string; branchNameAr: string;
  reasonId: string; reasonNameAr: string; reasonNameEn: string | null; note: string | null;
  /** The document date; null on a draft saved without one (it posts on the day it is posted). */
  docDate: string | null;
  createdAt: string; createdBy: string | null; updatedAt: string | null; updatedBy: string | null; postedAt: string | null; postedBy: string | null;
  cancelledAt: string | null; cancelledBy: string | null; cancelReason: string | null; entryId: string | null;
  lines: VoucherLine[]; costVisible: boolean; totalCost?: string | null;
};

export type VoucherReason = {
  id: string; direction: VoucherDirection; nameAr: string; nameEn: string | null; isActive: boolean;
  /** has an account mapped, and a voucher of this reason can post (the database's final rule) */
  accountMapped: boolean; usable: boolean;
  /** only for a member with accounting.settings.manage */
  accountId?: string | null; accountCode?: string | null; accountNameAr?: string | null; accountNameEn?: string | null;
};

export type VoucherFilters = {
  direction: VoucherDirection; status?: VoucherStatus[]; branchId?: string; warehouseId?: string; limit?: number; offset?: number;
};
