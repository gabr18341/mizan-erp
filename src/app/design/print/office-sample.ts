// Fabricated sample data for the unified-print design preview (/design/print) of the office documents only: purchase return, supplier
// payment, purchase invoice, journal entry and payroll run. Never read from or written to the database.
import type { JournalDetail } from "@/types/accounting";
import type { RunDetail } from "@/types/hr";
import type { PurchaseInvoiceDetail, ReturnDetail, SupplierPaymentDetail } from "@/types/purchases";
import type { CashBoxRef } from "@/types/sales";
import { acc, sampleBranchIds, sampleCashAccounts } from "../accounting-sample";

const SUPPLIER = { supplierId: "s1", supplierName: "مصنع البشير للأسمنت" };
const IDENTITY = { taxNumber: "300777666500003", commercialRegistration: "1010555444" };

export const sampleBoxes: CashBoxRef[] = sampleCashAccounts.map((c) => ({ id: c.id, name: c.name, kind: c.kind, currency: c.currency, branchId: c.branchId }));

export const samplePurchaseInvoice: PurchaseInvoiceDetail = {
  id: "pi1", number: "PI-2026-00118", status: "posted", ...SUPPLIER, supplierInvoiceNo: "BSH-77104", supplierInvoiceDate: "2026-12-16", invoiceDate: "2026-12-18", currency: "SDG",
  total: 4082500, balanceDue: 2082500, createdAt: "2026-12-18T09:00:00Z", dueDate: "2027-01-17", supplierTermsDays: 30,
  partyIdentity: IDENTITY, branchId: sampleBranchIds.main, warehouseId: "w1", warehouseName: "المخزن الرئيسي", orderId: "o1", orderNumber: "PO-2026-00057",
  exchangeRate: null, notes: "استلام الدفعة الأولى من أمر الشراء.", subtotal: 3600000, discountTotal: 50000, taxTotal: 532500, extraCostsTotal: 120000, supplierExtraAmount: 0, boxNames: {},
  paidAmount: 2000000, totalBase: 4082500, cancelReason: null, createdBy: null, supplierActive: true,
  lines: [
    { id: "pl1", lineNo: 1, itemId: "i1", itemCode: "CEM50", itemName: "أسمنت بورتلاندي 50 كجم", unitId: "u1", unitName: "كيس", qty: 200, factor: 1, baseQty: 200,
      unitCost: 8100, discount: 0, taxId: "t1", gross: 1620000, discountAmount: 0, net: 1620000, taxAmount: 243000, lineTotal: 1863000, batchNo: null, expiryDate: null,
      batchId: null, orderLineId: null, unitCostBase: 8400, allocatedExtra: 60000, note: null, trackBatches: false, warehouseId: "w1", warehouseName: "المخزن الرئيسي" },
    { id: "pl2", lineNo: 2, itemId: "i2", itemCode: "REB12", itemName: "حديد تسليح 12 مم", unitId: "u2", unitName: "طن", qty: 3, factor: 1, baseQty: 3,
      unitCost: 660000, discount: 0.025, taxId: "t1", gross: 1980000, discountAmount: 50000, net: 1930000, taxAmount: 289500, lineTotal: 2219500, batchNo: "B-2612",
      expiryDate: "2028-12-31", batchId: "b1", orderLineId: null, unitCostBase: 663300, allocatedExtra: 60000, note: null, trackBatches: true, warehouseId: "w1", warehouseName: "المخزن الرئيسي" },
  ],
  extraCosts: [{ lineNo: 1, description: "نقل من المصنع", amount: 120000, paidBy: "cash", cashAccountId: sampleCashAccounts[0].id, accountId: "a1" }],
  payments: [{ lineNo: 1, method: "bank", cashAccountId: sampleCashAccounts[1].id, currency: "SDG", amount: 2000000, reference: "TRX-55120" }],
  draftPayments: [], returnedBase: {},
};

export const samplePurchaseReturn: ReturnDetail = {
  id: "pr1", number: "PR-2026-00014", kind: "goods", ...SUPPLIER, originalInvoiceId: "pi1", originalNumber: "PI-2026-00118", returnDate: "2026-12-20",
  currency: "SDG", total: 93150, partyIdentity: IDENTITY, supplierRef: "CN-3391", notes: "أكياس ممزقة عند الاستلام.", warehouseName: "المخزن الرئيسي",
  branchId: sampleBranchIds.main, subtotal: 81000, discountTotal: 0, taxTotal: 12150, inventoryAmount: 81000, cogsAmount: 0,
  lines: [{ lineNo: 1, itemName: "أسمنت بورتلاندي 50 كجم", unitName: "كيس", qty: 10, unitCost: 8100, taxAmount: 12150, lineTotal: 93150, batchNo: null }],
};

export const sampleSupplierPayment: SupplierPaymentDetail = {
  id: "sp1", number: "SP-2026-00042", status: "posted", ...SUPPLIER, date: "2026-12-21", currency: "SDG", amount: 1000000, discount: 0, reference: "TRX-55871",
  hasAttachment: false, partyIdentity: IDENTITY, boxName: sampleCashAccounts[1].name, notes: "تسوية فاتورة ديسمبر بعد المرتجع.", exchangeRate: null,
  branchId: sampleBranchIds.main, cancelReason: null,
  allocations: [
    { documentType: "purchase_invoice", documentId: "pi1", number: "PI-2026-00118", amount: 1000000 },
  ],
};

export const sampleJournal: JournalDetail = {
  id: "e0000000-0000-4000-8000-000000000009", number: "JV-MAIN-000231", entryDate: "2026-12-21", status: "posted", sourceType: "manual",
  description: "إيجار وكهرباء ديسمبر", branchId: sampleBranchIds.main, reversalOf: null,
  lines: [
    { accountId: acc("5221").id, branchId: null, debit: "600000", credit: "", currency: null, memo: "إيجار ديسمبر" },
    { accountId: acc("5222").id, branchId: null, debit: "45000", credit: "", currency: null, memo: "كهرباء" },
    { accountId: acc("1121").id, branchId: null, debit: "", credit: "645000", currency: null, memo: "تحويل بنكك" },
  ],
};

const payLine = (id: string, code: string, name: string, basic: number, allowances: number, deductions: number, advances: number, paid: number) => {
  const net = basic + allowances - deductions - advances;
  return {
    id, employeeId: `emp-${id}`, employeeCode: code, fullName: name, branchId: sampleBranchIds.main, salaryCurrency: "SDG" as const, salaryBasic: basic, daysServed: 30,
    absentDays: 0, lateMinutes: 0, overtimeHours: 0, basic, allowances, deductions, employerContributions: 0, absence: 0, late: 0, overtime: 0, advances,
    adjustments: 0, net, paidAmount: paid, components: [], adjustmentRows: [], phone: null,
  };
};
export const samplePayrollRun: RunDetail = {
  id: "run1", number: "PR-2026-12", month: "2026-12-01", branchId: null, kind: "regular", correctsRunId: null, status: "approved", exchangeRate: null,
  reason: null, cancelReason: null, approvedAt: "2026-12-28T10:00:00Z", correctsRunNumber: null, corrections: [],
  lines: [
    payLine("l1", "E-014", "سارة محمد", 600000, 80000, 12000, 50000, 618000),
    payLine("l2", "E-021", "عمر الطيب", 450000, 40000, 9000, 0, 0),
    payLine("l3", "E-030", "هبة عبد الرحمن", 380000, 30000, 7600, 20000, 382400),
  ],
};
