import { z } from "zod";
import { cashConfirmSchema } from "@/lib/actions/cash-confirm-schema";
import { parseAmountInput } from "@/lib/money";
import { asciiDigits } from "@/lib/search/identity-term";
import { dropHidden } from "@/lib/search/number-term";
import { checkCustomerPhone, checkLegalText } from "./customer-model";
import type { LegalTextField } from "./customer-model";

// Light UX-level validation shared by the forms and the Actions; the RPCs are the authority (TRD 08 §2). Amounts are typed text
// (Arabic digits and separators accepted) and travel as ASCII decimal strings.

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

const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
/** T009: the number of the customer's own purchase order, its digits as the server stores them; the marks nobody sees that a number copied from WhatsApp carries go. */
const poNumber = z.string().transform(dropHidden).pipe(z.string().trim().max(60)).transform(asciiDigits).optional();
const method = z.enum(["cash", "bank", "credit", "cash_usd"]);

export const saleSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  draftId: z.uuid().optional(),
  /** the version of that draft the form holds (its updated_at, as the server wrote it) */
  version: z.string().max(40).optional(),
  warehouseId: z.uuid(),
  customerId: z.uuid().optional(),
  currency: z.enum(["SDG", "USD"]).optional(),
  notes: z.string().trim().max(400).optional(),
  customerPoNumber: poNumber,
  discount: decimalText(2, true).optional(),
  expectedTotal: z.string().regex(/^\d{1,13}(\.\d{1,4})?$/).optional(),
  usdRate: z.string().regex(/^\d{1,12}(\.\d{1,8})?$/).optional(),
  deliveryMode: z.enum(["immediate", "later"]).optional(),
  lines: z.array(z.object({ itemId: z.uuid(), itemUnitId: z.uuid(), qty: decimalText(6), unitPrice: decimalText(4, true), warehouseId: z.uuid().optional() })).min(1).max(500),
  payments: z.array(z.object({
    method,
    amount: decimalText(2), // the save takes at most 2 decimals (payments/amount_invalid)
    cashAccountId: z.uuid().optional(),
    reference: z.string().trim().max(120).optional(),
    attachmentPath: z.string().max(500).regex(/^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(jpg|png|webp|pdf)$/).optional(),
  })).min(1).max(10),
  cashConfirm: cashConfirmSchema,
});

/** Post a saved draft again with the approvals the refusal asked for (tokens of approval_request_v2; never re-saved: a token is bound to the draft's version). */
export const salePostSchema = z.object({
  companyId: z.uuid(),
  invoiceId: z.uuid(),
  approval: z.object({ discount_token: z.string().min(10).max(200).optional(), credit_token: z.string().min(10).max(200).optional() }),
  usdRate: z.string().regex(/^\d{1,12}(\.\d{1,8})?$/).optional(),
  cashConfirm: cashConfirmSchema,
});

/** Cancel a draft an abandoned sale left (sales.invoice.cancel; a draft needs no reason). */
export const saleDraftSchema = z.object({ companyId: z.uuid(), invoiceId: z.uuid() });

/** «ألغِ الفاتورة» of a posted invoice, with its reason. */
export const invoiceCancelSchema = z.object({ companyId: z.uuid(), invoiceId: z.uuid(), reason: z.string().trim().min(1).max(400), cashConfirm: cashConfirmSchema });

/** A manager's PIN for one sales invoice (approval_request_v2). The permission follows the reason on the server, never the browser's choice. */
export const saleApprovalSchema = z.object({
  companyId: z.uuid(),
  approverMemberId: z.uuid(),
  pin: z.string().min(1).max(32),
  context: z.object({ type: z.literal("sales_invoice"), id: z.uuid(), reason: z.string().regex(/^(discount|credit):[0-9.]+:[0-9.]+:[0-9]+$/).max(200) }),
});

export const saleRefsSchema = z.object({ companyId: z.uuid() });

export const saleApproversSchema = z.object({ companyId: z.uuid(), branchId: z.uuid(), kind: z.enum(["discount", "credit"]) });

export const returnSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  invoiceId: z.uuid(),
  lines: z.array(z.object({
    originalLineId: z.uuid(),
    qty: decimalText(6),
    /** the split of a line sold from several batches (qty in the line's unit, M-2) */
    batches: z.array(z.object({ batchId: z.uuid(), qty: decimalText(6) })).min(1).max(50).optional(),
    /** T012: where the goods come back to; absent = where the line was sold from */
    warehouseId: z.uuid().optional(),
  })).min(1).max(500),
  /** T012: these goods were never delivered: the credit note cancels them, and no stock moves */
  undelivered: z.boolean().optional(),
  // the refund is paid in the invoice's currency: sales_return_post refuses a payment without one (payments/currency_invalid)
  refund: z.object({ method: z.enum(["cash", "bank", "credit"]), cashAccountId: z.uuid().optional(), amount: decimalText(4), currency: z.enum(["SDG", "USD"]) }),
  notes: z.string().trim().max(400).optional(),
  cashConfirm: cashConfirmSchema,
});

export const receiptSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  customerId: z.uuid(),
  cashAccountId: z.uuid(),
  // to the cent in SDG and USD (N6 ruling: amount/invalid beyond 2 decimals)
  amount: decimalText(2),
  /** «على الحساب»: the whole amount stays on the customer's account (allocations: []); absent = oldest invoices first */
  onAccount: z.boolean().optional(),
  /** the debts the user named (N6): an invoice or a non-invoice debit each, in the debt's currency; the rest stays on account */
  allocations: z.array(z.union([
    z.object({ invoiceId: z.uuid(), amount: decimalText(2) }).strict(),
    z.object({ debitId: z.uuid(), amount: decimalText(2) }).strict(),
  ])).min(1).max(500).optional(),
  reference: z.string().trim().max(120).optional(),
  notes: z.string().trim().max(400).optional(),
});

export const attachmentOpenSchema = z.object({
  companyId: z.uuid(),
  ref: z.discriminatedUnion("kind", [
    z.object({ kind: z.literal("payment"), documentId: z.uuid(), lineNo: z.number().int().min(1).max(10) }),
    z.object({ kind: z.literal("receipt"), voucherId: z.uuid() }),
  ]),
});

export const shareSchema = z.object({
  companyId: z.uuid(),
  docType: z.enum(["sales_invoice", "sales_return", "customer_receipt", "sales_quote", "purchase_order", "customer_statement"]),
  docId: z.uuid(),
});

export const reminderSchema = z.object({ companyId: z.uuid(), customerId: z.uuid(), /** false: a member who does not cover every branch (the server gives him no statement link) */ withLink: z.boolean().optional() });

export const reportRangeSchema = z.object({ from: date.optional(), to: date.optional() });

export { ATTACHMENT_MAX_BYTES, ATTACHMENT_TYPES } from "./attachment";

/**
 * customer_upsert from the customers screen and the sale form's quick add (nav round N1). `id` absent = a new customer. On an edit, a key
 * that is absent is left as it is and null clears it (the RPC's own rule). The phone is checked and normalised here as on the form
 * (checkCustomerPhone); the limit and terms are typed text.
 */
const nullableText = (max: number) => z.string().trim().max(max).transform((s) => (s === "" ? null : s)).nullable().optional();
/** M5: one legal text: absent = unchanged, null or blank = cleared, else checked and cleaned (checkLegalText). */
const legalText = (field: LegalTextField) => z.string().max(1000).nullable().optional().transform((s, ctx) => {
  if (s === undefined || s === null) return s;
  const c = checkLegalText(field, s);
  if (!c.ok) {
    ctx.addIssue({ code: "custom", message: "invalid" });
    return z.NEVER;
  }
  return c.value;
});
/** A customer's phone in the one form the app stores (checkCustomerPhone): absent = unchanged, null or blank = cleared. */
const phoneText = z.string().max(40).nullable().optional().transform((s, ctx) => {
  if (s === undefined) return undefined;
  const p = checkCustomerPhone(s);
  if (p.kind === "invalid") {
    ctx.addIssue({ code: "custom", message: "invalid" });
    return z.NEVER;
  }
  return p.value;
});

export const customerSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  name: z.string().trim().min(1).max(200).optional(),
  code: z.string().trim().max(30).regex(/^\S*$/).transform((s) => (s === "" ? null : s)).nullable().optional(),
  phone: phoneText,
  address: nullableText(500),
  notes: nullableText(1000),
  currency: z.enum(["SDG", "USD"]).optional(),
  // at most 11 integer digits: the limit travels as a JSON number, exact up to 15 significant digits (review M9)
  creditLimit: z.string().regex(/^\d{1,11}(\.\d{1,4})?$/).nullable().optional(),
  paymentTermsDays: z.number().int().min(0).max(3650).nullable().optional(),
  priceListId: z.uuid().nullable().optional(),
  branchIds: z.array(z.uuid()).max(500).optional(),
  isActive: z.boolean().optional(),
  // M5 (migration 20270121000005): the type and the legal data, cleaned as the form cleans them (checkLegalText); "" / null clears
  customerType: z.enum(["individual", "company"]).optional(),
  taxNumber: legalText("taxNumber"),
  commercialRegistration: legalText("commercialRegistration"),
  nationalId: legalText("nationalId"),
  contactName: legalText("contactName"),
  email: legalText("email"),
  // T009 (20270123000002)
  city: legalText("city"),
  nameEn: legalText("nameEn"),
  passportNo: legalText("passportNo"),
  phone2: phoneText,
  whatsapp: phoneText,
  categoryId: z.uuid().nullable().optional(),
});

export const customerIdSchema = z.object({ companyId: z.uuid(), customerId: z.uuid() });

/** A signed decimal as typed (the server refuses a negative opening with credit_not_supported, O40: it must reach it). */
const signedText = z.string().trim().min(1).max(40).transform((s, ctx) => {
  const v = parseAmountInput(s);
  if (v === null) { ctx.addIssue({ code: "custom", message: "invalid" }); return z.NEVER; }
  return v;
});

/** customer_opening_set (nav round N4 item 1): amounts in the customer's currency; the server checks the rest. */
export const customerOpeningSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  customerId: z.uuid(),
  branchId: z.uuid().optional(),
  lines: z.array(z.object({ amount: signedText, dueDate: date.optional(), reference: z.string().trim().min(1).max(60).optional() })).min(1).max(200),
});

export const customerOpeningUndoSchema = z.object({ companyId: z.uuid(), openingId: z.uuid(), reason: z.string().trim().min(1).max(400) });

export const customerDebtsSchema = z.object({ companyId: z.uuid(), customerId: z.uuid() });

// ---------------------------------------------------------------- quotes (Task 9)
/** The quote form (sales_quote_save): up to 200 lines (the RPC's limit), the price as typed (>= 0, at most 4 decimals: numeric(20,4)). */
export const quoteSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  id: z.uuid().optional(),
  branchId: z.uuid(),
  customerId: z.uuid().optional(),
  currency: z.enum(["SDG", "USD"]).optional(),
  quoteDate: date.optional(),
  validUntil: z.union([date, z.literal("")]).optional(),
  priceListId: z.uuid().optional(),
  discount: decimalText(2, true).optional(),
  notes: z.string().trim().max(400).optional(),
  customerPoNumber: poNumber,
  lines: z.array(z.object({ itemId: z.uuid(), itemUnitId: z.uuid(), qty: decimalText(6), unitPrice: decimalText(4, true), warehouseId: z.uuid().optional() })).min(1).max(200),
});

export const quoteStatusSchema = z.object({ companyId: z.uuid(), id: z.uuid(), status: z.enum(["sent", "accepted", "rejected"]) });
export const quoteIdSchema = z.object({ companyId: z.uuid(), id: z.uuid() });
/** «مدّد الصلاحية»: a new end date (the server refuses one before the quote's date: valid_until/before_quote_date). */
export const quoteValiditySchema = z.object({ companyId: z.uuid(), id: z.uuid(), validUntil: date });
