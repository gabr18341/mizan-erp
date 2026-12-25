// Fabricated sample data of the T012 previews (/design/deliveries): one invoice of 20 cartons and more, sold from two warehouses and delivered in parts.
// The RPC answers are in the RPCs' own shape, so a preview goes through the same readers as a page. Never read from or written to the database.
import type { ItemWarehouseBalance } from "@/types/inventory";
import type { Json } from "@/types/database";
import type { DeliveryNote } from "@/types/delivery";
import type { CustomerRow, InvoiceDetail, InvoiceListRow, QuoteDetail, ReturnDetail, SaleDraft } from "@/types/sales";
import type { SharedReturn } from "@/types/share";
import { BT, I, PEOPLE, W, sampleNames, sampleWarehouses } from "./stock-sample";
import { sampleShell } from "./sample";

const id = (n: number) => `f0000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
export const INVOICE = id(1), NOTES = { first: id(11), second: id(12), reversed: id(13) };
const B1 = sampleShell.branches[0].id;
const customer = "مطعم النيل الأزرق";
const names = (i: string) => { const x = sampleNames.items[i]; return { item_id: i, code: x.code, name_ar: x.nameAr, name_en: x.nameEn }; };
const wh = (w: string) => { const x = sampleWarehouses.find((y) => y.id === w)!; return { id: w, nameAr: x.nameAr, nameEn: x.nameEn ?? null }; };
const CARTON = { unit_ar: "كرتونة", unit_en: "Carton" }, PIECE = { unit_ar: "حبة", unit_en: "Piece" };

/** delivery_load: 8 of the 20 cartons left in the main store, the milk by batch; the rice waits in the back store. */
export const sampleLoad: Json = {
  invoice_id: INVOICE, number: "INV-MAIN-000151", invoice_date: "2026-12-20", status: "posted", delivery_mode: "later", branch_id: B1, customer, delivery_status: "partial", unpaid: true,
  warehouses: [
    { warehouse_id: W.main, name_ar: wh(W.main).nameAr, name_en: wh(W.main).nameEn, lines: [
      { invoice_line_id: id(21), line_no: 1, ...names(I.sugar), ...CARTON, factor: 24, sold: 20, delivered: 12, cancelled: 0, remaining: 8, track_batches: false, on_hand: 264, batches: null },
      { invoice_line_id: id(22), line_no: 2, ...names(I.milk), ...PIECE, factor: 1, sold: 40, delivered: 0, cancelled: 0, remaining: 40, track_batches: true, on_hand: 54,
        batches: [{ batch_id: BT.milkA, batch_no: "LB-2611", expiry_date: "2027-03-31", on_hand: 30 }, { batch_id: BT.milkB, batch_no: "LB-2702", expiry_date: "2027-08-31", on_hand: 24 }] },
    ] },
    { warehouse_id: W.back, name_ar: wh(W.back).nameAr, name_en: wh(W.back).nameEn, lines: [
      { invoice_line_id: id(23), line_no: 3, ...names(I.rice), ...PIECE, factor: 1, sold: 15, delivered: 0, cancelled: 0, remaining: 15, track_batches: false, on_hand: 40, batches: null },
    ] },
  ],
};

const slip = (note: string, number: string, over: Record<string, unknown>, lines: Record<string, unknown>[]) => ({
  at: "2026-12-23T10:30:00+02:00", direction: "out", source: "delivery_note", source_type: "delivery_note", source_id: note, reversal: false, cancelled: false, number, doc_date: "2026-12-23", warehouse_id: W.main,
  warehouse_name: wh(W.main).nameAr, warehouse_name_en: wh(W.main).nameEn, branch_id: B1, items: lines.length, documents: 1, created_by: PEOPLE.store, users: 1, party: { kind: "customer", name: customer, name_en: "Blue Nile Restaurant" },
  shift: null, note: { id: note, number, kind: "later", invoice_id: INVOICE, invoice_number: "INV-MAIN-000151", receiver_name: "عثمان علي" }, lines, ...over });
const line = (item: string, qty: number, unit: typeof PIECE, base: number, remaining: number) => ({ ...names(item), batch_no: null, expiry_date: null, qty, ...unit, base_qty: base, base_unit_ar: "حبة", base_unit_en: "Piece", remaining });
const SLIPS = [
  slip(NOTES.second, "DN-MAIN-000018", {}, [line(I.sugar, 7, CARTON, 168, 8)]),
  slip(NOTES.reversed, "DN-MAIN-000016", { at: "2026-12-22T09:00:00+02:00", doc_date: "2026-12-22", cancelled: true }, [line(I.sugar, 6, CARTON, 144, 9)]),
  slip(NOTES.first, "DN-MAIN-000015", { at: "2026-12-21T12:15:00+02:00", doc_date: "2026-12-21" }, [line(I.sugar, 5, CARTON, 120, 15)]),
];
/** The slips of the invoice are those of its notes. */
export const noteSlips = (note?: string): Json => ({ rows: SLIPS.filter((s) => !note || s.source_id === note), from: null, to: null, cost_visible: false, number_cut: false, truncated: false, next: null }) as Json;
export const sampleNote = (which: keyof typeof NOTES): DeliveryNote => {
  const s = SLIPS.find((x) => x.source_id === NOTES[which])!;
  const reversed = which === "reversed";
  return { id: NOTES[which], number: s.number, kind: "later", status: reversed ? "reversed" : "posted", invoiceId: INVOICE, branchId: B1, warehouseId: W.main, warehouse: wh(W.main), noteDate: s.doc_date, receiverName: "عثمان علي",
    notes: which === "second" ? "سيارة العميل خ 4471" : null, createdBy: PEOPLE.store, reverseDate: reversed ? "2026-12-22" : null, reverseReason: reversed ? "خرجت كرتونة ناقصة" : null, reversedBy: reversed ? PEOPLE.store : null };
};

const waiting = (n: number, inv: string, date: string, days: number, who: string, item: string, w: string, unit: typeof PIECE, sold: number, delivered: number) => ({
  line_id: id(30 + n), invoice_id: n < 3 ? INVOICE : id(40 + n), invoice_number: inv, invoice_date: date, days, customer_id: id(50 + n), customer: who, ...names(item), warehouse_id: w, warehouse_name: wh(w).nameAr, warehouse_name_en: wh(w).nameEn,
  ...unit, sold, delivered, cancelled: 0, remaining: sold - delivered });
export const sampleUndelivered: Json = { totals: { lines: 5, invoices: 3 }, truncated: false, next: null, rows: [
  waiting(4, "INV-MAIN-000118", "2026-11-14", 41, "بقالة الصفا", I.flour, W.back, PIECE, 60, 25),
  waiting(3, "INV-MAIN-000140", "2026-12-09", 16, "مخبز السلام", I.oil, W.main, CARTON, 10, 0),
  waiting(0, "INV-MAIN-000151", "2026-12-20", 5, customer, I.sugar, W.main, CARTON, 20, 12),
  waiting(1, "INV-MAIN-000151", "2026-12-20", 5, customer, I.milk, W.main, PIECE, 40, 0),
  waiting(2, "INV-MAIN-000151", "2026-12-20", 5, customer, I.rice, W.back, PIECE, 15, 0),
] };

const invLine = (n: number, item: string, unit: string, q: string, price: string, total: string, w: string, delivered: string, remaining: string, factor = "1"): InvoiceDetail["lines"][number] => ({
  id: id(20 + n), lineNo: n, itemName: `${sampleNames.items[item].nameAr} (${unit})`, qty: q, factor, unitPrice: price, lineTotal: total, batches: [], warehouse: wh(w), delivery: { delivered, cancelled: "0", remaining } });
export const sampleInvoice: InvoiceDetail = {
  id: INVOICE, number: "INV-MAIN-000151", date: "2026-12-20", status: "posted", customerId: id(50), customerName: customer, currency: "SDG", total: "864500.00", openAmount: "364500.00", origin: "backoffice", branchId: B1, warehouseId: W.main,
  customerPhone: "+249912345678", customerIsCash: false, paidAmount: "500000.00", balanceDue: "364500.00", allocated: "0", dueDate: "2027-01-19", notes: null, mine: true, deliveryMode: "later",
  delivery: { status: "partial", sold: "75", delivered: "12", cancelled: "0" },
  lines: [invLine(1, I.sugar, "كرتونة", "20", "29000", "580000.00", W.main, "12", "8", "24"), invLine(2, I.milk, "حبة", "40", "3750", "150000.00", W.main, "0", "40"), invLine(3, I.rice, "حبة", "15", "8966.6667", "134500.00", W.back, "0", "15")],
  payments: [{ lineNo: 1, method: "bank", currency: "SDG", amount: "500000", reference: "TRX-88120", hasAttachment: false }, { lineNo: 2, method: "credit", currency: "SDG", amount: "364500", reference: null, hasAttachment: false }],
};
const row = (n: number, number: string, date: string, who: string, total: string, open: string, delivery: InvoiceListRow["delivery"]): InvoiceListRow => ({ id: n === 1 ? INVOICE : id(60 + n), number, date, status: "posted", customerId: id(50 + n), customerName: who, currency: "SDG", total, openAmount: open, origin: "backoffice", delivery });
export const sampleInvoices: InvoiceListRow[] = [
  row(4, "INV-MAIN-000153", "2026-12-24", "عميل نقدي", "42500", "0", null), row(5, "INV-MAIN-000152", "2026-12-23", "فندق الواحة", "318000", "318000", { status: "none", sold: "30", delivered: "0", cancelled: "0" }),
  row(1, "INV-MAIN-000151", "2026-12-20", customer, "864500", "364500", { status: "partial", sold: "75", delivered: "12", cancelled: "0" }),
  row(6, "INV-MAIN-000147", "2026-12-18", "بقالة الصفا", "96000", "0", { status: "done", sold: "12", delivered: "12", cancelled: "0" }),
];

export const sampleCustomers: CustomerRow[] = [
  { id: id(59), code: "CASH", name: "عميل نقدي", phone: null, currency: "SDG", isCash: true, priceListId: null },
  { id: id(50), code: "C-0007", name: customer, phone: "+249912345678", currency: "SDG", isCash: false, priceListId: null },
];
export const sampleDraft: SaleDraft = {
  id: id(2), updatedAt: "2026-12-25T08:00:00Z", createdBy: sampleShell.userId, warehouseId: W.main, customerId: id(50), discount: "0", notes: "", deliveryMode: "later",
  lines: [
    { itemId: I.sugar, itemUnitId: id(71), qty: "20", price: "29000", taxId: null, code: "SUG1", name: sampleNames.items[I.sugar].nameAr, unitName: "كرتونة", warehouseId: null, factor: "24" },
    { itemId: I.milk, itemUnitId: id(72), qty: "40", price: "3750", taxId: null, code: "MLK1", name: sampleNames.items[I.milk].nameAr, unitName: "حبة", warehouseId: null, factor: "1" },
    { itemId: I.rice, itemUnitId: id(73), qty: "15", price: "9000", taxId: null, code: "RICE5", name: sampleNames.items[I.rice].nameAr, unitName: "حبة", warehouseId: W.back, factor: "1" },
  ],
  payments: [{ method: "credit", amount: "865000", cashAccountId: "", reference: "", attachmentPath: null }],
};
export const sampleCredit: ReturnDetail = {
  id: id(3), number: "RET-MAIN-000011", date: "2026-12-25", status: "posted", customerId: id(50), customerName: customer, currency: "SDG", total: "232000", invoiceId: INVOICE, invoiceNumber: "INV-MAIN-000151", undelivered: true,
  customerPhone: "+249912345678", customerIsCash: false, subtotal: "232000", discountTotal: "0", taxTotal: "0", cashRefund: "0", balanceCredit: "232000", notes: null,
  lines: [{ lineNo: 1, itemName: sampleNames.items[I.sugar].nameAr, qty: "8", unitPrice: "29000", lineTotal: "232000" }], refunds: [{ method: "credit", currency: "SDG", amount: "232000" }],
};
/** A price quote whose last line will be sold from the other warehouse. */
export const sampleQuote: QuoteDetail = {
  id: id(4), number: "QUO-MAIN-000007", status: "draft", date: "2026-12-25", validUntil: "2027-01-08", expired: false, customerId: id(50), customerName: customer, currency: "SDG", total: "865000", branchId: sampleShell.branches[0].id,
  customerPhone: "+249912345678", customerIsCash: false, customerActive: true, priceListId: null, discount: "0", subtotal: "865000", discountTotal: "0", taxTotal: "0", notes: null, createdBy: sampleShell.userId, invoice: null,
  lines: sampleDraft.lines.map((l, n) => ({ lineNo: n + 1, itemId: l.itemId, itemUnitId: l.itemUnitId, code: l.code ?? "", name: l.name, unitName: l.unitName, qty: l.qty, price: l.price ?? "", listPrice: l.price ?? null, taxId: null,
    lineTotal: String(Number(l.qty) * Number(l.price)), warehouseId: l.warehouseId })),
};
/** The credit note as document_view gives it, on the company of another printed sample. */
export const creditPaper = (like: SharedReturn): SharedReturn => ({ ...like, document: { ...like.document, number: sampleCredit.number, date: sampleCredit.date, original_number: "INV-MAIN-000151", undelivered: true } });

export const sampleItemStock: ItemWarehouseBalance[] = [
  { warehouseId: W.main, code: "MAIN", nameAr: wh(W.main).nameAr, nameEn: wh(W.main).nameEn, isActive: true, qty: "264", reserved: "192" },
  { warehouseId: W.back, code: "MAIN-2", nameAr: wh(W.back).nameAr, nameEn: wh(W.back).nameEn, isActive: true, qty: "30", reserved: "0" },
];
