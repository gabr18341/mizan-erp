// Fabricated sample data for the unified-print design preview (/design/print) only. Never read from or written to the database.
import type { CompanyIdentitySource } from "@/lib/print/company";
import type { OrderDetail } from "@/types/purchases";
import type { SharedDocument, SharedInvoice, SharedPayslip, SharedPurchaseOrder, SharedQuote, SharedReceipt, SharedReturn } from "@/types/share";

/** A company with its full legal identity (M3) and one with its name only. */
export const sampleCompany: CompanyIdentitySource = {
  name: "النيل للتجارة", legal_name: "شركة النيل للتجارة المحدودة", name_en: "Nile Trading Co. Ltd.", tax_number: "300123456700003",
  commercial_registration: "1010123456", address: "شارع الجمهورية", city: "الخرطوم", country: "السودان", phone: "+249 91 234 5678", email: "info@nile.example",
};
export const sampleBareCompany: CompanyIdentitySource = { name: "بقالة الأمل" };
export const sampleBranch = { name_ar: "فرع السوق العربي", name_en: "Souq Al-Arabi branch", address: "السوق العربي، الخرطوم", phone: "0912 345 678" };

/** A small square logo as a data URL (the company's upload is a signed URL of a PNG / JPEG / WebP). */
export const sampleLogo = `data:image/svg+xml;base64,${Buffer.from(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120"><rect width="120" height="120" fill="#0f3d3e"/><path d="M20 84h80M60 22v62M32 44h56M32 44l-10 24h20zM88 44l-10 24h20z" stroke="#fff" stroke-width="6" fill="none"/><circle cx="60" cy="22" r="6" fill="#c6601f"/></svg>',
).toString("base64")}`;

const lines = [
  { line_no: 1, item_name_ar: "أسمنت بورتلاندي 50 كجم", item_name_en: "Portland cement 50 kg", unit_name_ar: "كيس", unit_name_en: "bag", qty: 40, unit_price: 9500, discount: 0, tax_amount: 57000, line_total: 437000 },
  { line_no: 2, item_name_ar: "حديد تسليح 12 مم", item_name_en: null, unit_name_ar: "طن", unit_name_en: null, qty: 1.5, unit_price: 620000, discount: 15000, tax_amount: 137250, line_total: 1052250 },
  { line_no: 3, item_name_ar: "رمل ناعم", item_name_en: null, unit_name_ar: "متر مكعب", unit_name_en: null, qty: 6, unit_price: 18000, discount: 0, tax_amount: 16200, line_total: 124200 },
  { line_no: 4, item_name_ar: "طوب أحمر", item_name_en: null, unit_name_ar: "ألف طوبة", unit_name_en: null, qty: 3, unit_price: 85000, discount: 5000, tax_amount: 37500, line_total: 287500 },
];
const company = { ...sampleCompany } as SharedInvoice["company"];
const customer = { name: "مؤسسة الأمل للمقاولات", tax_number: "310998877600003", commercial_registration: null };

const invoice: SharedInvoice = {
  type: "sales_invoice", company, branch: sampleBranch, customer,
  document: { number: "INV-2026-00412", date: "2026-12-21", due_date: "2027-01-20", status: "posted", currency: "SDG", subtotal: 1693000, discount_total: 20000,
    tax_total: 247950, total: 1900950, paid_amount: 500000, balance_due: 1400950, open_amount: 1400950, change_amount: 0,
    notes: "التسليم في موقع العميل خلال 3 أيام عمل." },
  lines, payments: [{ method: "bank", currency: "SDG", amount: 500000, change_amount: 0 }],
};
const quote: SharedQuote = {
  type: "sales_quote", company: { name: "بقالة الأمل" }, branch: null, customer: { name: "أحمد عبد الله" },
  document: { number: "QT-2026-00031", date: "2026-12-01", valid_until: "2026-12-15", expired: true, status: "sent", currency: "SDG",
    subtotal: 105400, discount_total: 0, tax_total: 0, total: 105400, notes: null },
  lines: [
    { line_no: 1, item_name_ar: "زيت طعام 1.5 لتر", item_name_en: null, unit_name_ar: "عبوة", unit_name_en: null, qty: 12, unit_price: 4200, discount: 0, tax_amount: 0, line_total: 50400 },
    { line_no: 2, item_name_ar: "سكر 10 كجم", item_name_en: null, unit_name_ar: "كيس", unit_name_en: null, qty: 5, unit_price: 11000, discount: 0, tax_amount: 0, line_total: 55000 },
  ],
};
const salesReturn: SharedReturn = {
  type: "sales_return", company, branch: sampleBranch, customer: { name: customer.name },
  document: { number: "SR-2026-00009", date: "2026-12-22", status: "posted", original_number: "INV-2026-00412", currency: "SDG", subtotal: 9500, discount_total: 0,
    tax_total: 1425, total: 10925, cash_refund: 0, balance_credit: 10925, notes: "كيس تالف عند التسليم." },
  lines: [{ ...lines[0], qty: 1, tax_amount: 1425, line_total: 10925 }], payments: [],
};
const receipt: SharedReceipt = {
  type: "customer_receipt", company, branch: sampleBranch, customer: { name: customer.name },
  document: { number: "RV-2026-00188", date: "2026-12-21", status: "posted", currency: "SDG", amount: 500000, method: "bank", reference: "TRX-88213" },
  lines: [], allocations: [{ number: "INV-2026-00412", currency: "SDG", amount: 450000 }],
  debit_allocations: [{ kind: "opening_balance", date: "2026-10-01", reference: null, currency: "SDG", amount: 50000 }], on_account: 0,
};
const order: SharedPurchaseOrder = {
  type: "purchase_order", company, branch: sampleBranch, supplier: { name: "مصنع البشير للأسمنت" },
  document: { number: "PO-2026-00057", date: "2026-12-21", expected_date: "2026-12-28", status: "sent", notes: "التسليم على دفعتين." },
  lines: [{ line_no: 1, item_name_ar: "أسمنت بورتلاندي 50 كجم", item_name_en: "Portland cement 50 kg", unit_name_ar: "كيس", unit_name_en: "bag", qty: 400 }],
};
const payslip: SharedPayslip = {
  type: "payslip", company, branch: sampleBranch, employee: { name: "سارة محمد", code: "E-014" },
  document: { number: "PR-2026-12", month: "2026-12", kind: "regular", status: "paid", currency: "SDG", salary_currency: "SDG", salary_basic: 600000,
    days_served: 30, absent_days: 1, late_minutes: 45, overtime_hours: 4, basic: 600000, absence: 20000, late: 3000, overtime: 15000,
    allowances: 80000, deductions: 12000, adjustments: 0, advances: 50000, net: 610000, paid_amount: 610000 },
  lines: [{ kind: "allowance", code: "HOUSING", name_ar: "بدل سكن", amount: 80000 }, { kind: "deduction", code: "INS", name_ar: "تأمين", amount: 12000 }],
  adjustments: [],
};

export const sampleShared: Record<string, SharedDocument> = { invoice, quote, return: salesReturn, receipt, "po-share": order, payslip };

export const sampleOrder: OrderDetail = {
  id: "o1", number: "PO-2026-00057", status: "sent", source: "manual", supplierId: "s1", supplierName: "مصنع البشير للأسمنت", orderDate: "2026-12-21",
  expectedDate: "2026-12-28", currency: "SDG", warehouseId: "w1", branchId: "b1",
  partyIdentity: { taxNumber: "300777666500003", commercialRegistration: null },
  notes: "التسليم على دفعتين.", closeReason: null, supplierPhone: null, supplierActive: true, warehouseName: "المخزن الرئيسي", warehouseActive: true,
  lines: [
    { id: "l1", lineNo: 1, itemId: "i1", itemCode: "CEM50", itemName: "أسمنت بورتلاندي 50 كجم", unitId: "u1", unitName: "كيس", qty: 400, factor: 1, unitCost: 8100, receivedQty: 0, note: null, trackBatches: false },
    { id: "l2", lineNo: 2, itemId: "i2", itemCode: "REB12", itemName: "حديد تسليح 12 مم", unitId: "u2", unitName: "طن", qty: 2, factor: 1, unitCost: 610000, receivedQty: 0, note: null, trackBatches: false },
  ],
};
