import type { StockCtx } from "@/features/inventory/components/stock/views-common";
import type {
  AdjustmentDetail, AdjustmentRow, ApproverOption, CountDetail, CountRow, DocNames, OpeningDetail, OpeningRow, TransferDetail, TransferRow, WarehouseOption, CountReview, CountTillWarning, LateCount } from "@/types/stock";
import { todayIso } from "@/lib/date/dates";
import { CAT, U } from "./inventory-sample";
import { sampleShell } from "./sample";

// Fabricated sample data for the stock document previews (T003 9b). Never read from or written to the database. No cost anywhere.
const id = (n: number) => `bbbbbbbb-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [B1, B2] = sampleShell.branches.map((b) => b.id);
export const W = { main: id(1), back: id(2), kh: id(3) };
export const I = { sugar: id(11), rice: id(12), oil: id(13), milk: id(14), tea: id(15), flour: id(16) };
export const BT = { milkA: id(21), milkB: id(22) };
export const PEOPLE = { owner: sampleShell.userId, store: "cccccccc-0000-4000-8000-000000000001", manager: "cccccccc-0000-4000-8000-000000000002" };
const M = { owner: "dddddddd-0000-4000-8000-000000000001", store: "dddddddd-0000-4000-8000-000000000002", manager: "dddddddd-0000-4000-8000-000000000003" };

export const sampleWarehouses: WarehouseOption[] = [
  { id: W.main, code: "MAIN", nameAr: "المخزن الرئيسي", nameEn: "Main store", branchId: B1 },
  { id: W.back, code: "MAIN-2", nameAr: "مخزن الخلف", nameEn: "Back store", branchId: B1 },
  { id: W.kh, code: "KH", nameAr: "مخزن الخرطوم", nameEn: "Khartoum store", branchId: B2 },
];

export const sampleNames: DocNames = {
  items: {
    [I.sugar]: { id: I.sugar, code: "SUG1", nameAr: "سكر الأمل 1 كيلو", nameEn: "Al-Amal sugar 1 kg", baseUnitId: U.piece, trackBatches: false, isWeighed: false },
    [I.rice]: { id: I.rice, code: "RICE5", nameAr: "أرز بسمتي 5 كيلو", nameEn: "Basmati rice 5 kg", baseUnitId: U.piece, trackBatches: false, isWeighed: false },
    [I.oil]: { id: I.oil, code: "OIL2", nameAr: "زيت فول 2 لتر", nameEn: "Peanut oil 2 L", baseUnitId: U.piece, trackBatches: false, isWeighed: false },
    [I.milk]: { id: I.milk, code: "MLK1", nameAr: "لبن بودرة 400 جرام", nameEn: "Milk powder 400 g", baseUnitId: U.piece, trackBatches: true, isWeighed: false },
    [I.tea]: { id: I.tea, code: "TEA", nameAr: "شاي سائب", nameEn: "Loose tea", baseUnitId: U.kilo, trackBatches: false, isWeighed: true },
    [I.flour]: { id: I.flour, code: "FLR25", nameAr: "دقيق 25 كيلو", nameEn: "Flour 25 kg", baseUnitId: U.piece, trackBatches: false, isWeighed: false },
  },
  units: {
    [U.piece]: { id: U.piece, nameAr: "حبة", nameEn: "Piece", allowsFractions: false }, [U.carton]: { id: U.carton, nameAr: "كرتونة", nameEn: "Carton", allowsFractions: false },
    [U.kilo]: { id: U.kilo, nameAr: "كيلو", nameEn: "Kilo", allowsFractions: true },
  },
  batches: { [BT.milkA]: { batchNo: "LB-2611", expiryDate: "2027-03-31" }, [BT.milkB]: { batchNo: "LB-2702", expiryDate: "2027-08-31" } },
  warehouses: Object.fromEntries(sampleWarehouses.map((w) => [w.id, w])),
  people: Object.fromEntries([
    { userId: PEOPLE.owner, memberId: M.owner, email: "owner@alamal.sd", role: "owner" },
    { userId: PEOPLE.store, memberId: M.store, email: "store@alamal.sd", role: "storekeeper" },
    { userId: PEOPLE.manager, memberId: M.manager, email: "manager@alamal.sd", role: "branch_manager" },
  ].flatMap((p) => [[p.userId, p], [p.memberId, p]])),
};

export const sampleApprovers: ApproverOption[] = [
  { memberId: M.manager, email: "manager@alamal.sd", role: "branch_manager" },
  { memberId: M.owner, email: "owner@alamal.sd", role: "owner" },
];

const branchNames = Object.fromEntries(sampleShell.branches.map((b) => [b.id, b.nameAr]));
/** O22: piece and carton are whole numbers, kilo takes 3 decimals. */
export const sampleFractions: Record<string, boolean> = { [U.piece]: false, [U.carton]: false, [U.kilo]: true };
/** The preview company's zone, and its day as the server computes it (the preview page recomputes it at every render). */
export const PREVIEW_TZ = "Africa/Khartoum";
const day = { timezone: PREVIEW_TZ, today: todayIso(PREVIEW_TZ) };
const all = { transfer: true, count: true, countPost: true, adjust: true, opening: true, costView: true, voucher: true, voucherPost: true };
export const ownerCtx: StockCtx = { companyId: sampleShell.company.id, me: { userId: PEOPLE.owner, memberId: M.owner, role: "owner" }, branch: null, documentBranch: B1, branchNames, accessible: new Set([B1, B2]), allBranches: true, can: all, fractions: sampleFractions, ...day };
/** A storekeeper limited to the Khartoum branch, without inventory.cost.view nor inventory.adjust. */
export const storeCtx: StockCtx = {
  companyId: sampleShell.company.id, me: { userId: PEOPLE.store, memberId: M.store, role: "storekeeper" }, branch: B2, documentBranch: B2, branchNames: { [B2]: branchNames[B2] },
  accessible: new Set([B2]), allBranches: false, can: { transfer: true, count: true, countPost: false, adjust: false, opening: false, costView: false, voucher: true, voucherPost: true },
  fractions: sampleFractions, ...day,
};
export const storeWarehouses = sampleWarehouses.filter((w) => w.branchId === B2);
/** O21: what stock_transfer_destinations gives the limited storekeeper: every active warehouse of the company, with its branch name. */
export const sampleDestinations: WarehouseOption[] = sampleWarehouses.map((w) => ({ ...w, branchName: branchNames[w.branchId], branchNameEn: null }));

const at = (d: string) => `${d}:00+02:00`;

export const sampleTransfers: TransferRow[] = [
  { id: id(101), number: "TRF-MAIN-14", status: "sent", sourceWarehouseId: W.main, destWarehouseId: W.kh, sourceBranchId: B1, destBranchId: B2, createdAt: at("2026-12-02T09:10"), sentAt: at("2026-12-02T10:05"), receivedAt: null, cancelledAt: null, docDate: "2026-12-01", receiveDate: null },
  { id: id(102), number: "TRF-MAIN-13", status: "draft", sourceWarehouseId: W.main, destWarehouseId: W.back, sourceBranchId: B1, destBranchId: B1, createdAt: at("2026-12-02T08:40"), sentAt: null, receivedAt: null, cancelledAt: null, docDate: null, receiveDate: null },
  { id: id(103), number: "TRF-MAIN-12", status: "received", sourceWarehouseId: W.main, destWarehouseId: W.kh, sourceBranchId: B1, destBranchId: B2, createdAt: at("2026-11-30T12:00"), sentAt: at("2026-11-30T12:30"), receivedAt: at("2026-12-01T09:15"), cancelledAt: null, docDate: "2026-11-30", receiveDate: "2026-12-01" },
  { id: id(104), number: "TRF-MAIN-11", status: "cancelled", sourceWarehouseId: W.main, destWarehouseId: W.kh, sourceBranchId: B1, destBranchId: B2, createdAt: at("2026-11-29T11:00"), sentAt: null, receivedAt: null, cancelledAt: at("2026-11-29T11:20"), docDate: null, receiveDate: null },
];

const tLines: TransferDetail["lines"] = [
  { id: id(201), lineNo: 1, itemId: I.sugar, unitId: U.carton, factor: "24", qty: "10", baseQty: "240", batchId: null, note: null, qtyReceived: null, receiveNote: null },
  { id: id(202), lineNo: 2, itemId: I.rice, unitId: U.piece, factor: "1", qty: "40", baseQty: "40", batchId: null, note: null, qtyReceived: null, receiveNote: null },
  { id: id(203), lineNo: 3, itemId: I.milk, unitId: U.piece, factor: "1", qty: "60", baseQty: "60", batchId: BT.milkA, note: null, qtyReceived: null, receiveNote: null },
];
export const sampleTransferSent: TransferDetail = {
  ...sampleTransfers[0], note: "طلبية الأسبوع لفرع الخرطوم", autoReceive: false, createdBy: PEOPLE.owner, sentBy: PEOPLE.owner, receivedBy: null, cancelledBy: null, cancelReason: null,
  shortageApprovedBy: null, updatedAt: "2026-12-02T08:40:00Z", lines: tLines,
};
export const sampleTransferDraft: TransferDetail = { ...sampleTransferSent, ...sampleTransfers[1], note: null, sentBy: null, lines: tLines.slice(0, 2) };
/** The same draft as another session saved it (preview cookie mz-preview-changed): sugar 7 instead of 10, a later updatedAt. */
export const sampleTransferDraftChanged: TransferDetail = { ...sampleTransferDraft, updatedAt: "2026-12-02T09:15:00Z", lines: [{ ...tLines[0], qty: "7", baseQty: "168" }, tLines[1]] };
export const sampleTransferReceived: TransferDetail = {
  ...sampleTransferSent, ...sampleTransfers[2], receivedBy: PEOPLE.store, shortageApprovedBy: M.manager,
  lines: tLines.map((l, i) => ({ ...l, qtyReceived: i === 1 ? "38" : l.qty, receiveNote: i === 1 ? "كيسان ممزقان" : null })),
};

export const sampleCounts: CountRow[] = [
  { id: id(301), number: "CNT-KH-000007", status: "in_progress", warehouseId: W.kh, branchId: B2, scope: { kind: "category", categoryId: CAT.food }, startedAt: at("2026-12-03T07:30"), postedAt: null, cancelledAt: null },
  { id: id(302), number: "CNT-MAIN-000006", status: "submitted", warehouseId: W.main, branchId: B1, scope: { kind: "all" }, startedAt: at("2026-12-01T18:00"), postedAt: null, cancelledAt: null },
];
const cLines = [
  { id: id(401), lineNo: 1, itemId: I.sugar, batchId: null, countedQty: "236" },
  { id: id(402), lineNo: 2, itemId: I.rice, batchId: null, countedQty: "0" },
  { id: id(403), lineNo: 3, itemId: I.milk, batchId: BT.milkA, countedQty: null },
  { id: id(404), lineNo: 4, itemId: I.milk, batchId: BT.milkB, countedQty: "12" },
  { id: id(405), lineNo: 5, itemId: I.tea, batchId: null, countedQty: null },
  { id: id(406), lineNo: 6, itemId: I.flour, batchId: null, countedQty: null },
];
export const sampleCountOpen: CountDetail = {
  ...sampleCounts[0], note: null, startedBy: PEOPLE.store, submittedAt: null, submittedBy: null, postedBy: null, cancelledBy: null, cancelReason: null,
  lines: cLines.map((l) => ({ ...l, movesAfterQty: null, diffQty: null })),
};
export const sampleCountSubmitted: CountDetail = {
  ...sampleCountOpen, ...sampleCounts[1], submittedAt: at("2026-12-01T20:10"), submittedBy: PEOPLE.store,
  lines: cLines.map((l, i) => ({ ...l, countedQty: l.countedQty ?? (i === 4 ? "7.250" : null), bookQty: ["240", "3", "18", "12", "8", "15"][i], movesAfterQty: null, diffQty: null })),
};
export const sampleCountPosted: CountDetail = {
  ...sampleCountSubmitted, status: "posted", postedAt: at("2026-12-02T08:00"), postedBy: PEOPLE.manager,
  lines: sampleCountSubmitted.lines.map((l, i) => ({ ...l, movesAfterQty: ["-2", "0", "0", "0", "0", "0"][i], diffQty: l.countedQty === null ? null : ["-2", "-3", null, "0", "-0.75", null][i] })),
};

export const sampleAdjustments: AdjustmentRow[] = [
  { id: id(501), number: "ADJ-MAIN-9", kind: "write_off", status: "draft", warehouseId: W.main, branchId: B1, reason: "expired", createdAt: at("2026-12-03T08:00"), postedAt: null, docDate: null },
  { id: id(502), number: "ADJ-MAIN-8", kind: "write_off", status: "reversed", warehouseId: W.main, branchId: B1, reason: "damaged", createdAt: at("2026-11-28T10:00"), postedAt: at("2026-11-28T11:30"), docDate: "2026-11-26" },
  { id: id(503), number: "ADR-MAIN-2", kind: "reversal", status: "posted", warehouseId: W.main, branchId: B1, reason: "damaged", createdAt: at("2026-11-29T09:00"), postedAt: at("2026-11-29T09:00"), docDate: "2026-11-29" },
];
const aLines: AdjustmentDetail["lines"] = [
  { id: id(601), lineNo: 1, itemId: I.milk, unitId: U.piece, factor: "1", qty: "6", baseQty: "6", batchId: BT.milkA, reason: "expired", note: null },
  { id: id(602), lineNo: 2, itemId: I.oil, unitId: U.carton, factor: "12", qty: "1", baseQty: "12", batchId: null, reason: "damaged", note: "تسرّب في الكرتونة" },
];
export const sampleWriteOffDraft: AdjustmentDetail = {
  ...sampleAdjustments[0], note: null, version: 3, makers: [PEOPLE.store], createdBy: PEOPLE.store, updatedBy: PEOPLE.store, postedBy: null, approvedBy: null, selfApproved: false,
  cancelledAt: null, cancelledBy: null, cancelReason: null, reversesId: null, reversedById: null, reversesNumber: null, reversedByNumber: null, reversedAt: null, reversedBy: null, lines: aLines,
};
/** The same write-off as another session saved it (version 4: milk 4 instead of 6). */
export const sampleWriteOffDraftChanged: AdjustmentDetail = { ...sampleWriteOffDraft, version: 4, lines: [{ ...aLines[0], qty: "4", baseQty: "4" }, aLines[1]] };
export const sampleWriteOffReversed: AdjustmentDetail = {
  ...sampleWriteOffDraft, ...sampleAdjustments[1], version: 1, postedBy: PEOPLE.store, approvedBy: M.manager, reversedById: id(503), reversedByNumber: "ADR-MAIN-2", reversedAt: at("2026-11-29T09:00"), reversedBy: PEOPLE.owner,
};
export const sampleWriteOffPosted: AdjustmentDetail = { ...sampleWriteOffReversed, status: "posted", reversedById: null, reversedByNumber: null, reversedAt: null, reversedBy: null };
export const sampleReversal: AdjustmentDetail = {
  ...sampleWriteOffReversed, ...sampleAdjustments[2], note: "سُجّلت الكرتونة تالفة بالخطأ", makers: [PEOPLE.owner], createdBy: PEOPLE.owner, postedBy: PEOPLE.owner, approvedBy: null, selfApproved: true,
  reversesId: id(502), reversesNumber: "ADJ-MAIN-8", reversedById: null, reversedByNumber: null, reversedAt: null, reversedBy: null,
};

export const sampleOpenings: OpeningRow[] = [
  { id: id(701), status: "posted", entryDate: "2026-01-01", rowCount: 3, createdAt: at("2026-12-01T09:00"), createdBy: PEOPLE.owner, undoneAt: null, undoneBy: null, undoneReason: null, branchIds: [B1] },
  { id: id(702), status: "undone", entryDate: "2026-01-01", rowCount: 2, createdAt: at("2026-11-30T09:00"), createdBy: PEOPLE.owner, undoneAt: at("2026-11-30T12:00"), undoneBy: PEOPLE.owner, undoneReason: "تكلفة السكر خاطئة", branchIds: [B1] },
];
export const sampleOpening: OpeningDetail = {
  ...sampleOpenings[0],
  moves: [
    { id: id(801), warehouseId: W.main, itemId: I.sugar, batchId: null, qty: "240" },
    { id: id(802), warehouseId: W.main, itemId: I.rice, batchId: null, qty: "40" },
    { id: id(803), warehouseId: W.main, itemId: I.milk, batchId: BT.milkA, qty: "60" },
  ],
};

/** The review of sampleCountSubmitted (R46, T014): two of the sugar were sold after it was counted (236 of 240), so its difference is -4 and 234 are left. */
export const sampleCountExpectation: CountReview = {
  lines: [
    { lineId: id(401), currentQty: "238", afterQty: "-2", correctedMoves: 0, correctedQty: "0", diffQty: "-4", finalQty: "234" },
    { lineId: id(402), currentQty: "3", afterQty: "0", correctedMoves: 0, correctedQty: "0", diffQty: "-3", finalQty: "0" },
    { lineId: id(404), currentQty: "12", afterQty: "0", correctedMoves: 0, correctedQty: "0", diffQty: "0", finalQty: "12" },
    { lineId: id(405), currentQty: "8", afterQty: "0", correctedMoves: 0, correctedQty: "0", diffQty: "-0.75", finalQty: "7.25" },
  ],
  warnings: [],
};
/** The same review when a sale of the rice was cancelled after the rice was counted. */
export const sampleCountCorrected: CountReview = { ...sampleCountExpectation, lines: sampleCountExpectation.lines.map((l) => (l.lineId === id(402) ? { ...l, correctedMoves: 1, correctedQty: "2" } : l)) };
export const sampleTills: CountTillWarning[] = [
  { code: "TILL_NOT_SYNCED", tills: [{ code: "MAIN1", name: "كاشير المدخل", lastSyncAt: at("2026-12-01T17:20") }] },
  { code: "TILL_SALES_WAITING", count: 2, numbers: ["MAIN2-000118", "MAIN2-000119"] },
];
/** A posted count that two offline sales reached afterwards. */
export const sampleLateCounts: LateCount[] = [
  { countId: id(302), number: "CNT-MAIN-000006", warehouseId: W.main, branchId: B1, sales: 2, soldFrom: at("2026-12-01T17:40"), soldTo: at("2026-12-01T17:55"), items: [{ itemId: I.sugar, qty: "5" }, { itemId: I.tea, qty: "0.5" }] },
];
