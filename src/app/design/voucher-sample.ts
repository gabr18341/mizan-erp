import type { VoucherDetail, VoucherDirection, VoucherLine, VoucherList, VoucherReason, VoucherRow } from "@/types/voucher";
import { sampleShell } from "./sample";
import { BT, I, PEOPLE, W } from "./stock-sample";
import { U } from "./inventory-sample";

// Fabricated sample data for the manual stock voucher previews (side task SV-b). Never read from or written to the database.
// A member without inventory.cost.view gets the same data WITHOUT any cost key, exactly as the RPCs return it.
const id = (n: number) => `eeeeeeee-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [B1] = sampleShell.branches.map((b) => b.id);

export const R = { gift: id(1), damaged: id(2), internal: id(3), surplus: id(4), homemade: id(5) };
const ACC = { loss: id(31), adjust: id(32) };

export const sampleReasons: VoucherReason[] = [
  { id: R.gift, direction: "issue", nameAr: "عينات ومجاملات", nameEn: "Samples and gifts", isActive: true, accountMapped: true, usable: true, accountId: ACC.loss, accountCode: "5310", accountNameAr: "مصروف عينات", accountNameEn: "Samples expense" },
  { id: R.damaged, direction: "issue", nameAr: "تالف في المخزن", nameEn: null, isActive: true, accountMapped: false, usable: false, accountId: null, accountCode: null, accountNameAr: null, accountNameEn: null },
  { id: R.internal, direction: "issue", nameAr: "استخدام داخلي", nameEn: "Internal use", isActive: false, accountMapped: true, usable: false, accountId: ACC.loss, accountCode: "5310", accountNameAr: "مصروف عينات", accountNameEn: "Samples expense" },
  { id: R.surplus, direction: "receipt", nameAr: "زيادة جرد", nameEn: "Count surplus", isActive: true, accountMapped: true, usable: true, accountId: ACC.adjust, accountCode: "5320", accountNameAr: "تسويات المخزون", accountNameEn: "Stock adjustments" },
  { id: R.homemade, direction: "receipt", nameAr: "إنتاج داخلي", nameEn: null, isActive: true, accountMapped: false, usable: false, accountId: null, accountCode: null, accountNameAr: null, accountNameEn: null },
];
/** What a member without accounting.settings.manage reads: no account keys. */
export const reasonsWithoutAccounts = (rs: VoucherReason[]): VoucherReason[] => rs.map(({ id: i, direction, nameAr, nameEn, isActive, accountMapped, usable }) => ({ id: i, direction, nameAr, nameEn, isActive, accountMapped, usable }));
export const sampleReasonAccounts = [
  { id: ACC.loss, code: "5310", nameAr: "مصروف عينات", nameEn: "Samples expense" },
  { id: ACC.adjust, code: "5320", nameAr: "تسويات المخزون", nameEn: "Stock adjustments" },
  { id: id(33), code: "5330", nameAr: "مصروف تالف", nameEn: "Damaged goods expense" },
];

const head = (n: number, direction: VoucherDirection, status: "draft" | "posted" | "cancelled", reasonId: string, reasonAr: string, warehouse: "main" | "back") => ({
  id: id(100 + n), number: `${direction === "issue" ? "ISS" : "RCT"}-MAIN-${String(n).padStart(4, "0")}`, direction, status,
  warehouseId: warehouse === "main" ? W.main : W.back, warehouseCode: warehouse === "main" ? "MAIN" : "MAIN-2", warehouseNameAr: warehouse === "main" ? "المخزن الرئيسي" : "مخزن الخلف",
  branchId: B1, branchNameAr: sampleShell.branches[0].nameAr, reasonId, reasonNameAr: reasonAr, reasonNameEn: null as string | null, note: null as string | null,
});
const row = (h: ReturnType<typeof head>, lines: number, createdAt: string, posted: string | null, total?: string, docDate: string | null = null): VoucherRow => ({
  ...h, lines, docDate, createdAt, createdBy: PEOPLE.store, postedAt: posted, postedBy: posted ? PEOPLE.owner : null, cancelledAt: null, ...(total !== undefined ? { totalCost: total } : {}),
});

export function sampleVoucherList(direction: VoucherDirection, costVisible: boolean): VoucherList {
  const gift = direction === "issue" ? R.gift : R.surplus;
  const reasonAr = direction === "issue" ? "عينات ومجاملات" : "زيادة جرد";
  const cost = (v: string) => (costVisible ? v : undefined);
  return {
    costVisible, hasMore: false,
    rows: [
      row(head(3, direction, "draft", gift, reasonAr, "main"), 2, "2026-11-30T09:10:00Z", null),
      row(head(2, direction, "posted", gift, reasonAr, "main"), 3, "2026-11-28T08:00:00Z", "2026-11-28T08:20:00Z", cost("84500"), "2026-11-26"),
      row(head(1, direction, "posted", gift, reasonAr, "back"), 1, "2026-11-20T10:00:00Z", "2026-11-20T10:05:00Z", cost("26500"), "2026-11-20"),
      { ...row(head(4, direction, "cancelled", gift, reasonAr, "main"), 1, "2026-11-18T10:00:00Z", null), cancelledAt: "2026-11-18T11:00:00Z" },
    ],
  };
}

const line = (n: number, itemId: string, code: string, nameAr: string, unitId: string, unitNameAr: string, qty: string, extra: Partial<VoucherLine> = {}): VoucherLine => ({
  lineId: id(200 + n), lineNo: n, itemId, itemCode: code, itemNameAr: nameAr, unitId, unitNameAr, factor: "1", qty, baseQty: qty, batchId: null, batchNo: null, expiryDate: null, note: null, batches: [], ...extra,
});

/** One voucher: draft / posted of a direction; without costVisible no cost key exists at all. */
export function sampleVoucher(direction: VoucherDirection, status: "draft" | "posted", costVisible: boolean, docDate?: string | null): VoucherDetail {
  const receipt = direction === "receipt";
  const h = head(status === "draft" ? 3 : 2, direction, status, receipt ? R.surplus : R.gift, receipt ? "زيادة جرد" : "عينات ومجاملات", "main");
  const c = <T,>(v: T) => (costVisible ? v : undefined);
  const sugar = line(1, I.sugar, "SUG1", "سكر الأمل 1 كيلو", U.piece, "حبة", "12", receipt ? { ...(costVisible ? { costKnown: true, unitCost: "2650", ...(status === "posted" ? { costAmount: "31800" } : {}) } : { costKnown: true }) } : status === "posted" && costVisible ? { costAmount: "31800" } : {});
  const milk = line(2, I.milk, "MLK1", "لبن بودرة 400 جرام", U.piece, "حبة", "24", receipt
    ? { batchId: status === "posted" ? BT.milkA : null, batchNo: "LB-2611", expiryDate: "2027-03-31", batches: status === "posted" ? [{ batchId: BT.milkA, batchNo: "LB-2611", expiryDate: "2027-03-31", baseQty: "24" }] : [], ...(costVisible ? { costKnown: true, unitCost: null, ...(status === "posted" ? { costAmount: "44400" } : {}) } : { costKnown: true }) }
    : { batchId: status === "posted" ? BT.milkA : null, batchNo: status === "posted" ? "LB-2611" : null, expiryDate: status === "posted" ? "2027-03-31" : null, batches: status === "posted" ? [{ batchId: BT.milkA, batchNo: "LB-2611", expiryDate: "2027-03-31", baseQty: "24" }] : [], ...(status === "posted" && costVisible ? { costAmount: "44400" } : {}) });
  const tea = line(3, I.tea, "TEA", "شاي سائب", U.kilo, "كيلو", "2.5", {});
  return {
    ...h, docDate: docDate !== undefined ? docDate : status === "posted" ? "2026-11-26" : null, createdAt: "2026-11-28T08:00:00Z", createdBy: PEOPLE.store, updatedAt: "2026-11-28T08:05:00Z", updatedBy: PEOPLE.store,
    postedAt: status === "posted" ? "2026-11-28T08:20:00Z" : null, postedBy: status === "posted" ? PEOPLE.owner : null, cancelledAt: null, cancelledBy: null, cancelReason: null,
    entryId: status === "posted" ? id(300) : null, lines: [sugar, milk, tea], costVisible, ...c(status === "posted" ? { totalCost: "76200" } : {}),
    note: "عينات لمعرض الخرطوم",
  };
}
/** The average cost per base unit of the receipt's items, as the cost holder's page reads it (item_costs). */
export const sampleAverages: Record<string, string | null> = { [I.sugar]: "2640", [I.milk]: "1850", [I.tea]: null };
