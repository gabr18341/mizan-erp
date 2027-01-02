import { z } from "zod";
import { cashConfirmSchema } from "@/lib/actions/cash-confirm-schema";
import { parseAmountInput } from "@/lib/money";

// Light UX-level validation of the purchase forms (T005 Task 11); the RPCs are the authority (TRD 08 §2). Amounts and quantities are typed
// text (Arabic digits and separators accepted) and travel as ASCII decimal strings; the service turns them into JSON numbers.

/** A decimal typed by a person, > 0 (or >= 0), at most `scale` decimals. */
function decimalText(scale: number, allowZero = false) {
  return z.string().trim().min(1).transform((s, ctx) => {
    const v = parseAmountInput(s);
    const decimals = v?.split(".")[1]?.length ?? 0;
    const n = v === null ? NaN : Number(v);
    if (v === null || v.startsWith("-") || decimals > scale || !(allowZero ? n >= 0 : n > 0) || n >= 1_000_000_000_000) {
      ctx.addIssue({ code: "custom", message: "invalid" });
      return z.NEVER;
    }
    return v;
  });
}
/** A signed amount (an opening line may be negative: the server says credit_not_supported). */
const signedText = z.string().trim().min(1).transform((s, ctx) => {
  const v = parseAmountInput(s);
  if (v === null || (v.split(".")[1]?.length ?? 0) > 2) {
    ctx.addIssue({ code: "custom", message: "invalid" });
    return z.NEVER;
  }
  return v;
});
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const text = (max: number) => z.string().trim().max(max).optional().transform((s) => (s ? s : undefined));
const nullableText = (max: number) => z.string().trim().max(max).nullable().optional().transform((s) => (s === undefined ? undefined : s ? s : null));

export const supplierSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  name: z.string().trim().min(1).max(200).optional(),
  code: z.string().trim().max(30).regex(/^\S*$/).transform((s) => (s === "" ? null : s)).nullable().optional(),
  phone: z.string().trim().max(30).nullable().optional().transform((s) => (s === undefined ? undefined : s ? s : null)),
  address: nullableText(500),
  notes: nullableText(1000),
  currency: z.enum(["SDG", "USD"]).optional(),
  paymentTermsDays: z.number().int().min(0).max(3650).nullable().optional(),
  isActive: z.boolean().optional(),
  // M6 (20270121000006): legal, contact and bank data; absent = unchanged, null = cleared (the server checks shape and check digits)
  taxNumber: nullableText(40),
  commercialRegistration: nullableText(60),
  contactName: nullableText(200),
  email: nullableText(254),
  bankName: nullableText(100),
  bankAccountNo: nullableText(40),
  iban: nullableText(34),
  // T009 (20270123000003)
  supplierKind: z.enum(["local", "imported"]).nullable().optional(),
  country: z.string().regex(/^[A-Z]{2}$/).nullable().optional(),
  categoryId: z.uuid().nullable().optional(),
  // at most 11 integer digits: it travels as a JSON number (customerSchema's rule)
  creditLimit: z.string().regex(/^\d{1,11}(\.\d{1,4})?$/).nullable().optional(),
});
export type SupplierInput = z.infer<typeof supplierSchema>;

export const supplierIdSchema = z.object({ companyId: z.uuid(), supplierId: z.uuid() });

export const supplierOpeningSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  supplierId: z.uuid(),
  branchId: z.uuid().optional(),
  lines: z.array(z.object({ amount: signedText, dueDate: date.optional(), reference: z.string().trim().min(1).max(60).optional() })).min(1).max(200),
});
export const supplierOpeningUndoSchema = z.object({ companyId: z.uuid(), openingId: z.uuid(), reason: z.string().trim().min(1).max(400) });

/** A file's rows as import_*_validate takes them: text values only (a spreadsheet cell). */
const importRows = z.array(z.record(z.string(), z.string())).min(1).max(1000);
export const partyImportValidateSchema = z.object({ companyId: z.uuid(), kind: z.enum(["suppliers", "customers"]), rows: importRows });
export const partyImportApplySchema = partyImportValidateSchema.extend({ requestId: z.uuid(), fileName: z.string().trim().max(200).optional() });

// ---------------------------------------------------------------- purchase orders
export const orderSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  requestId: z.uuid(),
  warehouseId: z.uuid().optional(),
  supplierId: z.uuid().optional(),
  orderDate: date.optional(),
  expectedDate: date.nullable().optional(),
  notes: z.string().trim().max(1000).nullable().optional(),
  status: z.enum(["draft", "sent"]).optional(),
  lines: z.array(z.object({ itemId: z.uuid(), unitId: z.uuid(), qty: decimalText(6), unitCost: decimalText(4, true).optional(), note: text(400) })).min(1).max(200).optional(),
});
export type OrderInput = z.infer<typeof orderSchema>;
export const orderCloseSchema = z.object({ companyId: z.uuid(), orderId: z.uuid(), reason: z.string().trim().max(400) });
export const shortagesSchema = z.object({ companyId: z.uuid(), warehouseId: z.uuid() });

// ---------------------------------------------------------------- purchase invoices
export const invoiceSchema = z.object({
  id: z.uuid().optional(),
  /** the version of that draft the form holds */
  version: z.string().max(40).optional(),
  requestId: z.uuid(),
  warehouseId: z.uuid(),
  supplierId: z.uuid(),
  supplierInvoiceNo: text(60),
  invoiceDate: date.optional(),
  /** T009: the date on the supplier's own invoice; null = none; absent = unchanged */
  supplierInvoiceDate: date.nullable().optional(),
  /** M2: the due date: a day the person chose; null = automatic (the date + the supplier's terms, resolved at post); absent = unchanged */
  dueDate: date.nullable().optional(),
  /** an override of the rate of the invoice date (purchases.rate.override); absent = the rate of the date */
  exchangeRate: z.string().regex(/^\d{1,12}(\.\d{1,6})?$/).optional(),
  orderId: z.uuid().optional(),
  notes: text(1000),
  /** T013: with the invoice, or later and in stages. Absent = the page is older than the system and knows of none: it is passed on as absent */
  receiptMode: z.enum(["immediate", "later"]).optional(),
  /** when a later purchase is awaited; null = not known */
  expectedArrivalDate: date.nullable().optional(),
  lines: z.array(z.object({
    itemId: z.uuid(), unitId: z.uuid(), qty: decimalText(6), unitCost: decimalText(4, true),
    /** the discount as the person typed it: a PERCENT (0 <= p < 100); the service sends the fraction (carry 4) */
    discountPercent: z.string().trim().max(10).optional(),
    taxId: z.uuid().optional(), batchNo: text(60), expiryDate: date.optional(), orderLineId: z.uuid().optional(), note: text(400),
    /** T013: the line's own warehouse; null = the invoice's. Absent = the page is older than the system and knows of none: it is passed on as absent */
    warehouseId: z.uuid().nullable().optional(),
  })).min(1).max(200),
  extraCosts: z.array(z.object({ description: text(200), amount: decimalText(2), paidBy: z.enum(["cash", "supplier"]), cashAccountId: z.uuid().optional() })).max(20).default([]),
  payments: z.array(z.object({ method: z.enum(["cash", "bank"]), amount: decimalText(2), cashAccountId: z.uuid().optional(), reference: text(120) })).max(5).default([]),
});
export type PurchaseInvoiceInput = z.infer<typeof invoiceSchema>;
export const invoiceSaveSchema = z.object({ companyId: z.uuid(), invoice: invoiceSchema });
/** «احفظ ورحّل»: the draft saved and posted in one step; `postRequestId` is the post's own idempotency key (one per attempt). */
export const invoiceConfirmSchema = invoiceSaveSchema.extend({ postRequestId: z.uuid(), cashConfirm: cashConfirmSchema });
export const invoicePostSchema = z.object({ companyId: z.uuid(), invoiceId: z.uuid(), requestId: z.uuid(), cashConfirm: cashConfirmSchema });
export const invoiceCancelSchema = z.object({ companyId: z.uuid(), invoiceId: z.uuid(), reason: z.string().trim().max(400) });
export const priceSetSchema = z.object({ companyId: z.uuid(), itemId: z.uuid(), unitId: z.uuid(), price: decimalText(4, true) });

// ---------------------------------------------------------------- returns and credit notes
export const returnSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  kind: z.enum(["goods", "price_credit"]),
  invoiceId: z.uuid().optional(),
  supplierId: z.uuid().optional(),
  warehouseId: z.uuid().optional(),
  branchId: z.uuid().optional(),
  returnDate: date.optional(),
  supplierRef: text(60),
  notes: text(1000),
  /** with an invoice: its lines; without one (fix round 1): the items, their price and, for a batch item, the batch */
  lines: z.array(z.union([
    // T013: the batch that goes back, of a purchase received by notes. Absent = the page did not say one: it is passed on as absent
    z.object({ originalLineId: z.uuid(), qty: decimalText(6), batchId: z.uuid().optional() }),
    z.object({ itemId: z.uuid(), unitId: z.uuid(), qty: decimalText(6), unitCost: decimalText(4, true), taxId: z.uuid().optional(), batchId: z.uuid().optional() }),
  ])).max(200).optional(),
  amount: decimalText(2).optional(),
  taxId: z.uuid().optional(),
});
export type ReturnInput = z.infer<typeof returnSchema>;

// ---------------------------------------------------------------- claims (T013 PR 3)
export const claimSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  invoiceId: z.uuid(),
  /** absent = the day the server posts it */
  claimDate: date.optional(),
  notes: text(400),
  outcome: z.enum(["open", "accepted", "rejected"]),
  supplierRef: text(60),
  /** T013 PR 5a: the freight and expenses of the lost goods too. Sent only when it is so */
  includesExpenses: z.literal(true).optional(),
  lines: z.array(z.object({ invoiceLineId: z.uuid(), unitId: z.uuid(), qty: decimalText(6), reason: z.enum(["missing", "damaged"]) })).min(1).max(200),
});
export type ClaimInput = z.infer<typeof claimSchema>;
export const claimSettleSchema = z.object({
  companyId: z.uuid(), requestId: z.uuid(), claimId: z.uuid(), outcome: z.enum(["accepted", "rejected"]), amount: decimalText(2), settleDate: date.optional(), supplierRef: text(60),
});
export type ClaimSettleInput = z.infer<typeof claimSettleSchema>;
const undo = { companyId: z.uuid(), requestId: z.uuid(), reason: z.string().trim().max(400) };
export const claimCancelSchema = z.object({ ...undo, claimId: z.uuid() });
export const settlementCancelSchema = z.object({ ...undo, settlementId: z.uuid() });

// ---------------------------------------------------------------- import expenses and their distribution (T013 PR 4a)
export const importSchema = z.object({ companyId: z.uuid(), invoiceId: z.uuid(), isImport: z.boolean(), incoterm: z.enum(["EXW", "FOB", "CIF"]).optional(), billOfLading: text(60), customsNo: text(60) });
export const distributionSchema = z.object({
  companyId: z.uuid(), requestId: z.uuid(), invoiceId: z.uuid(), receiptNoteId: z.uuid().optional(),
  /** absent = the day the server posts it; an edit never sends one */
  date: date.optional(),
  notes: text(400),
  sources: z.array(z.object({ journalLineId: z.uuid(), amount: decimalText(2), basis: z.enum(["value", "quantity", "weight", "manual"]),
    shares: z.array(z.object({ invoiceLineId: z.uuid(), amount: decimalText(2, true) })).max(200).optional() })).min(1).max(50),
  weights: z.array(z.object({ invoiceLineId: z.uuid(), weightKg: decimalText(6) })).max(200).optional(),
  replaces: z.object({ distributionId: z.uuid(), reason: z.string().trim().max(400) }).optional(),
});
export type DistributionInput = z.infer<typeof distributionSchema>;
export const distributionCancelSchema = z.object({ ...undo, distributionId: z.uuid() });
export const distributionFormSchema = z.object({ companyId: z.uuid(), invoiceId: z.uuid(), replacing: z.uuid().optional() });
export const expensePickSchema = z.object({ companyId: z.uuid(), search: z.string().trim().max(100) });

// ---------------------------------------------------------------- an expense of an import, from the window or the report (T013 PR 4b)
export const importExpenseSchema = z.object({
  companyId: z.uuid(), requestId: z.uuid(), accountId: z.uuid(), currency: z.enum(["SDG", "USD"]), amount: decimalText(2),
  payee: z.discriminatedUnion("type", [z.object({ type: z.literal("cash"), cashAccountId: z.uuid() }), z.object({ type: z.literal("supplier"), supplierId: z.uuid(), branchId: z.uuid() })]),
  taxAmount: decimalText(2).optional(),
  /** typed by who may; absent = the rate of its day */
  exchangeRate: decimalText(8).optional(),
  /** absent = the day the server posts it */
  date: date.optional(),
  /** of a bill: the day on the supplier's paper; the due date a person chose (absent = by his terms) */
  documentDate: date.optional(), dueDate: date.optional(),
  reference: text(60), description: text(300), attachmentPath: z.string().max(300).optional(),
  cashConfirm: cashConfirmSchema,
});
export type ImportExpenseInput = z.infer<typeof importExpenseSchema>;
export const importExpenseCancelSchema = z.object({ ...undo, expenseId: z.uuid() });
export const expenseDocsSchema = z.object({ companyId: z.uuid(), docs: z.array(z.object({ type: z.enum(["voucher", "purchase_expense"]), id: z.uuid() })).min(1).max(50) });
export const companySchema = z.object({ companyId: z.uuid() });
export const billSchema = z.object({ companyId: z.uuid(), expenseId: z.uuid() });

// ---------------------------------------------------------------- supplier payments
export const paymentSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  supplierId: z.uuid(),
  cashAccountId: z.uuid(),
  amount: decimalText(2),
  paymentDate: date.optional(),
  reference: text(120),
  notes: text(400),
  attachmentPath: z.string().max(300).optional(),
  discountEarned: decimalText(2).optional(),
  /** absent = the server's automatic plan; [] = all on account (an advance); else the named debts */
  allocations: z.array(z.object({ documentType: z.enum(["purchase_invoice", "supplier_credit"]), documentId: z.uuid(), amount: decimalText(2) })).max(200).optional(),
  /** his yes to paying more than is owed: the surplus he was shown (exceeds_owed) */
  confirmSurplus: decimalText(2).optional(),
  cashConfirm: cashConfirmSchema,
});
export type PaymentInput = z.infer<typeof paymentSchema>;
export const supplierDebtsSchema = z.object({ companyId: z.uuid(), supplierId: z.uuid() });
export const paymentAttachmentSchema = z.object({ companyId: z.uuid(), voucherId: z.uuid() });

export const itemFlagsSchema = z.object({ companyId: z.uuid(), itemIds: z.array(z.uuid()).min(1).max(200) });
export const orderReadSchema = z.object({ companyId: z.uuid(), orderId: z.uuid() });
export const itemBatchesSchema = z.object({ companyId: z.uuid(), itemId: z.uuid(), warehouseId: z.uuid() });
