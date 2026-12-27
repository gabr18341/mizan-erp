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
