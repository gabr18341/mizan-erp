import { z } from "zod";
import { parseAmountInput } from "@/lib/money";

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
const method = z.enum(["cash", "bank", "credit", "cash_usd"]);

export const saleSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  warehouseId: z.uuid(),
  customerId: z.uuid().optional(),
  notes: z.string().trim().max(400).optional(),
  lines: z.array(z.object({ itemId: z.uuid(), itemUnitId: z.uuid(), qty: decimalText(6), unitPrice: decimalText(4, true) })).min(1).max(500),
  payments: z.array(z.object({
    method,
    amount: decimalText(4),
    cashAccountId: z.uuid().optional(),
    reference: z.string().trim().max(120).optional(),
    attachmentPath: z.string().max(500).regex(/^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(jpg|png|webp|pdf)$/).optional(),
  })).min(1).max(10),
});

export const returnSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  invoiceId: z.uuid(),
  lines: z.array(z.object({ originalLineId: z.uuid(), qty: decimalText(6) })).min(1).max(500),
  refund: z.object({ method: z.enum(["cash", "bank", "credit"]), cashAccountId: z.uuid().optional(), amount: decimalText(4) }),
  notes: z.string().trim().max(400).optional(),
});

export const receiptSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  customerId: z.uuid(),
  cashAccountId: z.uuid(),
  amount: decimalText(4),
  reference: z.string().trim().max(120).optional(),
  notes: z.string().trim().max(400).optional(),
});

export const shareSchema = z.object({
  companyId: z.uuid(),
  docType: z.enum(["sales_invoice", "sales_return", "customer_receipt"]),
  docId: z.uuid(),
});

export const reminderSchema = z.object({ companyId: z.uuid(), customerId: z.uuid() });

export const reportRangeSchema = z.object({ from: date.optional(), to: date.optional() });

/** Bankak receipt image: what the storage bucket accepts (decision I of migration 20270112000007). */
export const ATTACHMENT_TYPES = ["image/jpeg", "image/png", "image/webp", "application/pdf"] as const;
export const ATTACHMENT_MAX_BYTES = 5 * 1024 * 1024;
