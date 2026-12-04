// Readers of the voucher RPC answers (pure, no server-only imports, so unit tests and the client bundle can use them).
// A cost key is read ONLY when the answer says cost_visible: a member without inventory.cost.view never gets one into a view model.
import type { Json } from "@/types/database";
import type { VoucherDetail, VoucherDirection, VoucherLine, VoucherList, VoucherReason, VoucherRow, VoucherStatus } from "@/types/voucher";

type O = Record<string, unknown>;
const o = (v: unknown): O => (v && typeof v === "object" && !Array.isArray(v) ? (v as O) : {});
const arr = (v: unknown): O[] => (Array.isArray(v) ? v.map(o) : []);
const s = (v: unknown): string => (v === null || v === undefined ? "" : String(v));
const sn = (v: unknown): string | null => (v === null || v === undefined ? null : String(v));
/** numeric text as the table holds it, without trailing zeros: "24.000000" -> "24" */
export function plainNum(v: unknown): string | null {
  if (v === null || v === undefined) return null;
  const t = String(v);
  return t.includes(".") ? t.replace(/0+$/, "").replace(/\.$/, "") : t;
}
const dir = (v: unknown): VoucherDirection => (v === "receipt" ? "receipt" : "issue");
const status = (v: unknown): VoucherStatus => (v === "posted" || v === "cancelled" ? v : "draft");

export function readVoucherList(data: Json | null): VoucherList {
  const d = o(data);
  const costVisible = d.cost_visible === true;
  const rows: VoucherRow[] = arr(d.rows).map((r) => ({
    id: s(r.id), number: s(r.number), direction: dir(r.direction), status: status(r.status),
    warehouseId: s(r.warehouse_id), warehouseCode: s(r.warehouse_code), warehouseNameAr: s(r.warehouse_name_ar), branchId: s(r.branch_id), branchNameAr: s(r.branch_name_ar),
    reasonId: s(r.reason_id), reasonNameAr: s(r.reason_name_ar), reasonNameEn: sn(r.reason_name_en), note: sn(r.note), lines: Number(r.lines ?? 0),
    docDate: sn(r.doc_date), createdAt: s(r.created_at), createdBy: sn(r.created_by), postedAt: sn(r.posted_at), postedBy: sn(r.posted_by), cancelledAt: sn(r.cancelled_at),
    ...(costVisible && "total_cost" in r ? { totalCost: plainNum(r.total_cost) } : {}),
  }));
  return { rows, hasMore: d.has_more === true, costVisible };
}

export function readVoucherDetail(data: Json | null): VoucherDetail | null {
  const d = o(data);
  const v = o(d.voucher);
  if (!v.id) return null;
  const costVisible = d.cost_visible === true;
  const lines: VoucherLine[] = arr(d.lines).map((l) => ({
    lineId: s(l.line_id), lineNo: Number(l.line_no ?? 0), itemId: s(l.item_id), itemCode: s(l.item_code), itemNameAr: s(l.item_name_ar), unitId: s(l.unit_id), unitNameAr: s(l.unit_name_ar),
    factor: plainNum(l.factor) ?? "1", qty: plainNum(l.qty) ?? "0", baseQty: plainNum(l.base_qty) ?? "0", batchId: sn(l.batch_id), batchNo: sn(l.batch_no), expiryDate: sn(l.expiry_date), note: sn(l.note),
    batches: arr(l.batches).map((b) => ({ batchId: s(b.batch_id), batchNo: s(b.batch_no), expiryDate: sn(b.expiry_date), baseQty: plainNum(b.base_qty) ?? "0" })),
    ...("cost_known" in l ? { costKnown: l.cost_known === true } : {}),
    ...(costVisible && "unit_cost" in l ? { unitCost: plainNum(l.unit_cost) } : {}),
    ...(costVisible && "cost_amount" in l ? { costAmount: plainNum(l.cost_amount) } : {}),
  }));
  return {
    id: s(v.id), number: s(v.number), direction: dir(v.direction), status: status(v.status), warehouseId: s(v.warehouse_id), warehouseCode: s(v.warehouse_code), warehouseNameAr: s(v.warehouse_name_ar),
    branchId: s(v.branch_id), branchNameAr: s(v.branch_name_ar), reasonId: s(v.reason_id), reasonNameAr: s(v.reason_name_ar), reasonNameEn: sn(v.reason_name_en), note: sn(v.note), docDate: sn(v.doc_date),
    createdAt: s(v.created_at), createdBy: sn(v.created_by), updatedAt: sn(v.updated_at), updatedBy: sn(v.updated_by), postedAt: sn(v.posted_at), postedBy: sn(v.posted_by),
    cancelledAt: sn(v.cancelled_at), cancelledBy: sn(v.cancelled_by), cancelReason: sn(v.cancel_reason), entryId: sn(v.entry_id),
    lines, costVisible, ...(costVisible && "total_cost" in d ? { totalCost: plainNum(d.total_cost) } : {}),
  };
}

export function readVoucherReasons(data: Json | null): VoucherReason[] {
  return arr(o(data).reasons).map((r) => ({
    id: s(r.id), direction: dir(r.direction), nameAr: s(r.name_ar), nameEn: sn(r.name_en), isActive: r.is_active === true,
    accountMapped: r.account_mapped === true, usable: r.usable === true,
    ...("account_id" in r ? { accountId: sn(r.account_id), accountCode: sn(r.account_code), accountNameAr: sn(r.account_name_ar), accountNameEn: sn(r.account_name_en) } : {}),
  }));
}
