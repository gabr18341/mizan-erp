"use server";

import { z } from "zod";
import { fail, ok, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { attachmentProblem } from "./attachment";
import { salesService } from "./service";
import {
  attachmentOpenSchema, customerDebtsSchema, customerIdSchema, customerOpeningSchema, customerOpeningUndoSchema, customerSchema, invoiceCancelSchema, receiptSchema, reminderSchema, returnSchema, saleApprovalSchema, saleApproversSchema, saleDraftSchema, salePostSchema, saleRefsSchema,
  saleSchema, shareSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then the session, then exactly one service call. Not exported (a "use server" module
// may only export async functions).
async function run<S extends z.ZodType, T>(schema: S, input: unknown, call: (data: z.output<S>) => Promise<ActionResult<T>>): Promise<ActionResult<T>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await salesService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

/** «اعتمد البيع»: one idempotent save-and-post (see salesService.confirmSale). */
export async function confirmSaleAction(input: z.input<typeof saleSchema>) {
  return run(saleSchema, input, (d) => salesService.confirmSale(d));
}

/** The refused draft posted again with the approvals it asked for (APPROVAL_REQUIRED / CREDIT_LIMIT_EXCEEDED). */
export async function postSaleDraftAction(input: z.input<typeof salePostSchema>) {
  return run(salePostSchema, input, (d) => salesService.postSaleDraft(d.companyId, d.invoiceId, d.approval, d.usdRate, d.cashConfirm));
}

/** «ألغِ المسودة»: the draft a refused sale left, cancelled (sales.invoice.cancel). */
export async function cancelSaleDraftAction(input: z.input<typeof saleDraftSchema>) {
  return run(saleDraftSchema, input, (d) => salesService.cancelDraft(d.companyId, d.invoiceId));
}

/** «ألغِ الفاتورة»: a posted office sale, undone whole as of today (sales.invoice.cancel). */
export async function cancelInvoiceAction(input: z.input<typeof invoiceCancelSchema>) {
  return run(invoiceCancelSchema, input, (d) => salesService.cancelInvoice(d.companyId, d.invoiceId, d.reason, d.cashConfirm));
}

/** The PIN is never logged: it travels only to approval_request_v2 (TRD 03 §2). */
export async function requestSaleApprovalAction(input: z.input<typeof saleApprovalSchema>) {
  return run(saleApprovalSchema, input, (d) => salesService.requestApproval(d.companyId, d.approverMemberId, d.pin, d.context));
}

/** What a sale is valued with NOW (review I-3, C-1): the taxes, the dollar rate in force and the rounding step, re-read after the server computed another total. */
export async function saleRefsAction(input: z.input<typeof saleRefsSchema>) {
  return run(saleRefsSchema, input, async (d) => {
    const [taxes, rate, step] = await Promise.all([salesService.taxes(d.companyId), salesService.usdRate(d.companyId), salesService.priceStep(d.companyId)]);
    return ok({ taxes, usd: rate === null ? null : { rate, step } });
  });
}

/** Who may approve this kind of need at the invoice's branch (a hint list; the RPC decides). */
export async function saleApproversAction(input: z.input<typeof saleApproversSchema>) {
  return run(saleApproversSchema, input, async (d) => ok(await salesService.approvers(d.companyId, d.branchId, d.kind)));
}

export async function postReturnAction(input: z.input<typeof returnSchema>) {
  return run(returnSchema, input, (d) =>
    salesService.postReturn(d.companyId, {
      request_id: d.requestId,
      invoice_id: d.invoiceId,
      lines: d.lines.map((l) => ({
        original_line_id: l.originalLineId, qty: Number(l.qty),
        ...(l.batches ? { batches: l.batches.map((b) => ({ batch_id: b.batchId, qty: Number(b.qty) })) } : {}),
        ...(l.warehouseId ? { warehouse_id: l.warehouseId } : {}),
      })),
      ...(d.undelivered ? { undelivered: true } : {}),
      payments: [{ method: d.refund.method, amount: Number(d.refund.amount), currency: d.refund.currency, ...(d.refund.cashAccountId ? { cash_account_id: d.refund.cashAccountId } : {}) }],
      ...(d.notes ? { notes: d.notes } : {}),
    } as Json, d.cashConfirm));
}

export async function postReceiptAction(input: z.input<typeof receiptSchema>) {
  return run(receiptSchema, input, (d) =>
    salesService.postReceipt(d.companyId, {
      request_id: d.requestId,
      customer_id: d.customerId,
      cash_account_id: d.cashAccountId,
      amount: Number(d.amount),
      ...(d.allocations ? { allocations: d.allocations.map((a) => ("invoiceId" in a ? { invoice_id: a.invoiceId, amount: Number(a.amount) } : { debit_id: a.debitId, amount: Number(a.amount) })) }
        : d.onAccount ? { allocations: [] } : {}),
      ...(d.reference ? { reference: d.reference } : {}),
      ...(d.notes ? { notes: d.notes } : {}),
    } as Json));
}

export async function shareTokenAction(input: z.input<typeof shareSchema>) {
  return run(shareSchema, input, (d) => salesService.shareToken(d.companyId, d.docType, d.docId));
}

/** «ألغِ الرابط» (nav N4b item 9): share_link_revoke for a document the member can see (the RPC decides). */
export async function revokeShareAction(input: z.input<typeof shareSchema>) {
  return run(shareSchema, input, (d) => salesService.revokeShareLinks(d.companyId, d.docType, d.docId));
}

export async function debtReminderAction(input: z.input<typeof reminderSchema>) {
  return run(reminderSchema, input, (d) => salesService.reminder(d.companyId, d.customerId, d.withLink ?? true));
}

const uploadSchema = z.object({
  companyId: z.uuid(),
  file: z.instanceof(File).refine((f) => attachmentProblem(f) !== "size", { message: "size" })
    .refine((f) => attachmentProblem(f) !== "type", { message: "type" }),
});

/** The Bankak receipt image of a bank payment (FormData: companyId, file). Returns the storage path the payment keeps. */
export async function uploadPaymentAttachmentAction(form: FormData) {
  return run(uploadSchema, { companyId: form.get("companyId"), file: form.get("file") }, (d) => salesService.uploadPaymentAttachment(d.companyId, d.file));
}

/** «افتح الصورة»: a 60-second link to the receipt image of a saved payment or receipt, only if the caller can read that document (branch scope). */
export async function openPaymentAttachmentAction(companyId: string, ref: z.input<typeof attachmentOpenSchema>["ref"]) {
  return run(attachmentOpenSchema, { companyId, ref }, (d) => salesService.openAttachment(d.companyId, d.ref));
}

/** «احفظ العميل» on the customers screen and the sale form's quick add (customer_upsert; sales.customers.manage is checked by the RPC). */
export async function saveCustomerAction(input: z.input<typeof customerSchema>) {
  return run(customerSchema, input, ({ companyId, ...rest }) => salesService.saveCustomer(companyId, rest));
}

/** «أوقف العميل» (customer_deactivate). */
export async function deactivateCustomerAction(input: z.input<typeof customerIdSchema>) {
  return run(customerIdSchema, input, (d) => salesService.deactivateCustomer(d.companyId, d.customerId));
}

/** «سجّل الرصيد الافتتاحي» on the customer page (customer_opening_set; accounting.opening is checked by the RPC). */
export async function setCustomerOpeningAction(input: z.input<typeof customerOpeningSchema>) {
  return run(customerOpeningSchema, input, ({ companyId, ...rest }) => salesService.setOpening(companyId, rest));
}

/** «تراجع عن الرصيد الافتتاحي» (customer_opening_undo; the owner only). */
export async function undoCustomerOpeningAction(input: z.input<typeof customerOpeningUndoSchema>) {
  return run(customerOpeningUndoSchema, input, (d) => salesService.undoOpening(d.companyId, d.openingId, d.reason));
}

/** The open debts of one customer for the collect screen (report_ar_aging {customer_id} items; sales.customers.view is the report's). */
export async function customerDebtsAction(input: z.input<typeof customerDebtsSchema>) {
  return run(customerDebtsSchema, input, async (d) => {
    const a = await salesService.customerAging(d.companyId, d.customerId);
    return a ? ok(a.row?.items ?? []) : fail("INSUFFICIENT_PERMISSION");
  });
}
