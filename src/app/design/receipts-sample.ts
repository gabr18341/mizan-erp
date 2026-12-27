// Fabricated sample data of the T013 previews (/design/receipts): one purchase whose goods went into two warehouses, with a numbered paper for each.
import type { Json } from "@/types/database";
import type { PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { ReceiptNote } from "@/types/receipt";
import { samplePurchaseInvoice } from "./print/office-sample";
import { sampleShell } from "./sample";
import { I, PEOPLE, W, sampleNames, sampleWarehouses } from "./stock-sample";

const id = (n: number) => `13000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
export const PURCHASE = id(1);
const B1 = sampleShell.branches[0].id;
const wh = (w: string) => { const x = sampleWarehouses.find((y) => y.id === w)!; return { nameAr: x.nameAr, nameEn: x.nameEn }; };
export const PAPERS = { main: id(11), back: id(12) } as const;

const line = (n: number, item: string, w: string, qty: number, unit: string, factor: number, cost: number, batch?: string): PurchaseInvoiceDetail["lines"][number] => ({
  id: id(20 + n), lineNo: n, itemId: item, itemCode: sampleNames.items[item].code, itemName: sampleNames.items[item].nameAr, unitId: `u${factor}`, unitName: unit, qty, factor, baseQty: qty * factor, unitCost: cost, discount: 0, taxId: null,
  gross: qty * cost, discountAmount: 0, net: qty * cost, taxAmount: 0, lineTotal: qty * cost, batchNo: batch ?? null, expiryDate: batch ? "2027-08-31" : null, batchId: batch ? "b1" : null, orderLineId: null, unitCostBase: cost / factor, allocatedExtra: 0,
  note: null, trackBatches: !!batch, warehouseId: w, warehouseName: wh(w).nameAr });
const lines = [line(1, I.sugar, W.main, 20, "كرتونة", 24, 60000), line(2, I.rice, W.back, 80, "حبة", 1, 9500), line(3, I.milk, W.back, 40, "حبة", 1, 4200, "LB-2708")];
const total = lines.reduce((a, l) => a + l.lineTotal, 0);
/** posted, a draft, cancelled, or every line in the invoice's own warehouse */
export const samplePurchase = (state: "posted" | "draft" | "cancelled" | "one" = "posted"): PurchaseInvoiceDetail => ({
  ...samplePurchaseInvoice, id: PURCHASE, number: state === "draft" ? null : "PUR-MAIN-000207", status: state === "one" ? "posted" : state, supplierInvoiceNo: "BSH-77218", supplierInvoiceDate: null, invoiceDate: "2026-12-26", dueDate: "2027-01-25",
  warehouseId: W.main, warehouseName: wh(W.main).nameAr, branchId: B1, orderId: null, orderNumber: null, notes: null, extraCosts: [], extraCostsTotal: 0, payments: [], paidAmount: 0, subtotal: total, discountTotal: 0, taxTotal: 0, total, totalBase: total, balanceDue: total,
  cancelReason: state === "cancelled" ? "سُجّلت مرتين" : null, lines: state === "one" ? lines.map((l) => ({ ...l, warehouseId: W.main, warehouseName: wh(W.main).nameAr })) : lines });
export const sampleReceiptSupplier = { id: samplePurchaseInvoice.supplierId, code: "S-014", name: samplePurchaseInvoice.supplierName, phone: null, address: null, currency: "SDG", paymentTermsDays: 30, notes: null, isActive: true } as unknown as SupplierRow;

const names = (item: string) => { const x = sampleNames.items[item]; return { item_id: item, code: x.code, name_ar: x.nameAr, name_en: x.nameEn }; };
const PIECE = { unit_ar: "حبة", unit_en: "Piece" }, CARTON = { unit_ar: "كرتونة", unit_en: "Carton" }, BASE = { base_unit_ar: "حبة", base_unit_en: "Piece" };
const slip = (which: keyof typeof PAPERS, cancelled: boolean, rows: object[]) => ({
  at: "2026-12-26T11:20:00+02:00", direction: "in", source: "purchase_invoice", source_type: "purchase_invoice", source_id: PURCHASE, reversal: false, cancelled, number: "PUR-MAIN-000207", doc_date: "2026-12-26",
  warehouse_id: W[which], warehouse_name: wh(W[which]).nameAr, warehouse_name_en: wh(W[which]).nameEn, branch_id: B1, items: rows.length, documents: 1, created_by: PEOPLE.store, users: 1,
  party: { kind: "supplier", name: samplePurchaseInvoice.supplierName, name_en: null }, shift: null, lines: rows,
  note: { id: PAPERS[which], number: `GRN-MAIN-00009${which === "main" ? 4 : 5}`, kind: "immediate", invoice_id: PURCHASE, invoice_number: "PUR-MAIN-000207" } });
export const receiptSlips = (cancelled = false): Json => ({ from: null, to: null, cost_visible: false, number_cut: false, truncated: false, next: null, rows: [
  slip("back", cancelled, [{ ...names(I.rice), ...PIECE, ...BASE, batch_no: null, expiry_date: null, qty: 80, base_qty: 80 }, { ...names(I.milk), ...PIECE, ...BASE, batch_no: "LB-2708", expiry_date: "2027-08-31", qty: 40, base_qty: 40 }]),
  slip("main", cancelled, [{ ...names(I.sugar), ...CARTON, ...BASE, batch_no: null, expiry_date: null, qty: 20, base_qty: 480 }]),
] }) as Json;
export const sampleReceipt = (which: keyof typeof PAPERS, cancelled = false): ReceiptNote => ({ id: PAPERS[which], number: `GRN-MAIN-00009${which === "main" ? 4 : 5}`, kind: "immediate", status: cancelled ? "reversed" : "posted", invoiceId: PURCHASE, branchId: B1,
  warehouseId: W[which], warehouse: wh(W[which]), noteDate: "2026-12-26", deliveredBy: null, notes: null, reverseDate: cancelled ? "2026-12-27" : null, reverseReason: cancelled ? "سُجّلت مرتين" : null });

// ---------------------------------------------------------------- the same goods received later: 12 of 20 cartons and all the rice came, the milk (batches) and 8 cartons are awaited
export const LATER = id(2);
export const LATER_NOTES = { first: id(31), second: id(32), third: id(33) } as const;
type LaterNote = keyof typeof LATER_NOTES;
const LATER_NO = "PUR-MAIN-000211";
const got: Record<number, number> = { 1: 12, 2: 80, 3: 0 };
export const sampleLater = (state: "part" | "none" | "draft" | "cancelled" = "part"): PurchaseInvoiceDetail => { const p = samplePurchase(state === "draft" ? "draft" : "posted"); const base = p.lines.map((l) => ({ ...l, batchNo: null, expiryDate: null, batchId: null }));
  const came = (n: number) => (state === "part" ? got[n] : 0);
  return { ...p, id: LATER, number: state === "draft" ? null : LATER_NO, status: state === "draft" ? "draft" : state === "cancelled" ? "cancelled" : "posted", cancelReason: state === "cancelled" ? "اعتذر المورد" : null, receiptMode: "later", expectedArrivalDate: "2027-01-10",
    receipt: state === "draft" || state === "cancelled" ? null : { status: state === "part" ? "partial" : "none", ordered: 140, received: state === "part" ? 92 : 0, short: 0 },
    lines: base.map((l) => ({ ...l, receipt: state === "draft" ? null : { received: came(l.lineNo), short: 0, open: l.qty - came(l.lineNo) } })) }; };
const UNITS = { piece: { unit_id: "aaaaaaaa-0000-4000-8000-0000000000a1", name: "حبة", name_en: "Piece", factor: 1, allows_fractions: false }, carton: { unit_id: "aaaaaaaa-0000-4000-8000-0000000000a2", name: "كرتونة", name_en: "Carton", factor: 24, allows_fractions: false } };
const loadLine = (n: number, item: string, ordered: number, received: number, factor: number, units: object[], batches = false) => ({ invoice_line_id: id(20 + n), line_no: n, item_id: item, code: sampleNames.items[item].code, name: sampleNames.items[item].nameAr, name_en: sampleNames.items[item].nameEn,
  unit_id: (units[0] as { unit_id: string }).unit_id, units, ordered, received, short: 0, remaining: ordered - received, remaining_base: (ordered - received) * factor, track_batches: batches });
export const sampleReceiptLoad = { invoice: { id: LATER, number: LATER_NO, status: "posted", receipt_mode: "later", invoice_date: "2026-12-26", supplier_name: samplePurchaseInvoice.supplierName, expected_arrival_date: "2027-01-10", branch_id: B1, receipt_status: "partial" },
  warehouses: [
    { id: W.main, name: wh(W.main).nameAr, name_en: wh(W.main).nameEn, earliest_date: "2026-12-26", lines: [loadLine(1, I.sugar, 20, 12, 24, [UNITS.carton, UNITS.piece])] },
    { id: W.back, name: wh(W.back).nameAr, name_en: wh(W.back).nameEn, earliest_date: "2026-12-26", lines: [loadLine(3, I.milk, 40, 0, 1, [UNITS.piece], true)] },
  ], notes: [] } as Json;
/** the third note was written by mistake and cancelled */
const NOTE_OF: Record<LaterNote, { no: string; w: "main" | "back"; day: string; row: object }> = {
  first: { no: "GRN-MAIN-000097", w: "main", day: "2026-12-27", row: { ...names(I.sugar), ...CARTON, ...BASE, batch_no: null, expiry_date: null, qty: 12, base_qty: 288, remaining: 8 } },
  second: { no: "GRN-MAIN-000098", w: "back", day: "2026-12-27", row: { ...names(I.rice), ...PIECE, ...BASE, batch_no: null, expiry_date: null, qty: 80, base_qty: 80, remaining: 0 } },
  third: { no: "GRN-MAIN-000099", w: "back", day: "2026-12-27", row: { ...names(I.milk), ...PIECE, ...BASE, batch_no: "LB-2708", expiry_date: "2027-08-31", qty: 40, base_qty: 40, remaining: 0 } },
};
export const laterSlips = (only?: LaterNote): Json => ({ from: null, to: null, cost_visible: false, number_cut: false, truncated: false, next: null, rows: (["third", "second", "first"] as const).filter((k) => !only || k === only).map((k) => { const x = NOTE_OF[k];
  return { ...slip(x.w, k === "third", [x.row]), at: `${x.day}T10:15:00+02:00`, source: "receipt_note", source_type: "receipt_note", source_id: LATER_NOTES[k], number: x.no, doc_date: x.day,
    note: { id: LATER_NOTES[k], number: x.no, kind: "later", invoice_id: LATER, invoice_number: LATER_NO } }; }) }) as Json;
export const sampleLaterNote = (k: LaterNote): ReceiptNote => { const x = NOTE_OF[k]; return { id: LATER_NOTES[k], number: x.no, kind: "later", status: k === "third" ? "reversed" : "posted", invoiceId: LATER, branchId: B1, warehouseId: W[x.w], warehouse: wh(W[x.w]), noteDate: x.day,
  deliveredBy: k === "first" ? "سائق المورد" : null, notes: null, reverseDate: k === "third" ? "2026-12-27" : null, reverseReason: k === "third" ? "كُتبت التشغيلة خطأ" : null }; };
const unreceivedRow = (n: number, item: string, w: string, unit: { unit_ar: string; unit_en: string }, ordered: number, received: number, value: number) => ({ invoice_id: LATER, invoice_number: LATER_NO, invoice_date: "2026-12-26", expected_arrival_date: "2027-01-10", days: 1, supplier_id: null,
  supplier: samplePurchaseInvoice.supplierName, line_id: id(20 + n), ...names(item), warehouse_id: w, warehouse_name: wh(w).nameAr, warehouse_name_en: wh(w).nameEn, ...unit, ordered, received, short: 0, remaining: ordered - received, value });
/** what is left at the invoice's prices: 8 cartons at 60,000 and 40 pieces at 4,200 */
export const sampleUnreceived = (cost: boolean) => ({ rows: [unreceivedRow(1, I.sugar, W.main, CARTON, 20, 12, 480000), unreceivedRow(3, I.milk, W.back, PIECE, 40, 0, 168000)], totals: { lines: 2, invoices: 1, value: 648000 }, cost_visible: cost, truncated: false, next: null }) as Json;
