"use server";

import { z } from "zod";
import { fail, ok, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { purchasesService } from "./service";
import {
  invoiceCancelSchema, invoiceConfirmSchema, invoicePostSchema, invoiceSaveSchema, orderCloseSchema, orderSchema, partyImportApplySchema, partyImportValidateSchema,
  paymentAttachmentSchema, paymentSchema, priceSetSchema, returnSchema, shortagesSchema, supplierDebtsSchema, supplierIdSchema, supplierOpeningSchema,
  supplierOpeningUndoSchema, supplierSchema, claimCancelSchema, claimSchema, claimSettleSchema, settlementCancelSchema, itemFlagsSchema, orderReadSchema, itemBatchesSchema,
  distributionCancelSchema, distributionFormSchema, distributionSchema, expensePickSchema, importSchema, billSchema, companySchema, expenseDocsSchema, importExpenseCancelSchema, importExpenseSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then the session, then exactly one service call. Not exported (a "use server" module may only export
// async functions).
async function run<S extends z.ZodType, T>(schema: S, input: unknown, call: (data: z.output<S>) => Promise<ActionResult<T>>): Promise<ActionResult<T>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await purchasesService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

/** «احفظ المورد» (supplier_upsert; purchases.suppliers.manage is the RPC's). */
export async function saveSupplierAction(input: z.input<typeof supplierSchema>) {
  return run(supplierSchema, input, ({ companyId, ...rest }) => purchasesService.saveSupplier(companyId, rest));
}
/** «أوقف المورد» (supplier_deactivate); reactivating is saveSupplierAction {id, isActive: true}. */
export async function deactivateSupplierAction(input: z.input<typeof supplierIdSchema>) {
  return run(supplierIdSchema, input, (d) => purchasesService.deactivateSupplier(d.companyId, d.supplierId));
}
/** «سجّل الرصيد الافتتاحي» (supplier_opening_set; accounting.opening is the RPC's). */
export async function setSupplierOpeningAction(input: z.input<typeof supplierOpeningSchema>) {
  return run(supplierOpeningSchema, input, ({ companyId, ...rest }) => purchasesService.setOpening(companyId, rest));
}
/** «تراجع عن الرصيد الافتتاحي» (supplier_opening_undo; the owner). */
export async function undoSupplierOpeningAction(input: z.input<typeof supplierOpeningUndoSchema>) {
  return run(supplierOpeningUndoSchema, input, (d) => purchasesService.undoOpening(d.companyId, d.openingId, d.reason));
}

/** The suppliers or customers import: validate the file's rows (import_*_validate), then apply them once (import_*_apply). */
export async function validatePartyImportAction(input: z.input<typeof partyImportValidateSchema>) {
  return run(partyImportValidateSchema, input, (d) => purchasesService.importValidate(d.companyId, d.kind, d.rows));
}
export async function applyPartyImportAction(input: z.input<typeof partyImportApplySchema>) {
  return run(partyImportApplySchema, input, (d) => purchasesService.importApply(d.companyId, d.kind, d.rows, d.requestId, d.fileName));
}

/** «احفظ أمر الشراء» / «أرسل» (purchase_order_save). */
export async function saveOrderAction(input: z.input<typeof orderSchema>) {
  return run(orderSchema, input, ({ companyId, ...rest }) => purchasesService.saveOrder(companyId, rest));
}
/** «أغلق الأمر» / «ألغِ المسودة» (purchase_order_close). */
export async function closeOrderAction(input: z.input<typeof orderCloseSchema>) {
  return run(orderCloseSchema, input, (d) => purchasesService.closeOrder(d.companyId, d.orderId, d.reason));
}
/** «حوّل النقص إلى أوامر» (purchase_order_from_shortages). */
export async function ordersFromShortagesAction(input: z.input<typeof shortagesSchema>) {
  return run(shortagesSchema, input, (d) => purchasesService.ordersFromShortages(d.companyId, d.warehouseId));
}

/** «احفظ كمسودة» (purchase_invoice_save_draft). */
export async function savePurchaseDraftAction(input: z.input<typeof invoiceSaveSchema>) {
  return run(invoiceSaveSchema, input, (d) => purchasesService.saveInvoiceDraft(d.companyId, d.invoice));
}
/** «رحّل الفاتورة» from the form: the draft saved and posted as one idempotent step. */
export async function confirmPurchaseAction(input: z.input<typeof invoiceConfirmSchema>) {
  return run(invoiceConfirmSchema, input, (d) => purchasesService.confirmInvoice(d.companyId, d.invoice, d.postRequestId, d.cashConfirm));
}
/** «رحّل» a saved draft from its page. */
export async function postPurchaseAction(input: z.input<typeof invoicePostSchema>) {
  return run(invoicePostSchema, input, (d) => purchasesService.postInvoice(d.companyId, d.invoiceId, d.requestId, d.cashConfirm));
}
/** «ألغِ الفاتورة» (purchase_invoice_cancel). */
export async function cancelPurchaseAction(input: z.input<typeof invoiceCancelSchema>) {
  return run(invoiceCancelSchema, input, (d) => purchasesService.cancelInvoice(d.companyId, d.invoiceId, d.reason));
}
/** The quick edit of a sale price after a purchase (item_upsert; inventory.items.manage and inventory.prices.manage are the RPC's). */
export async function setSalePriceAction(input: z.input<typeof priceSetSchema>) {
  return run(priceSetSchema, input, (d) => purchasesService.setDefaultPrice(d.companyId, d.itemId, d.unitId, d.price));
}

/** «رحّل المرتجع» / «سجّل الإشعار الدائن» (purchase_return_post). */
export async function postPurchaseReturnAction(input: z.input<typeof returnSchema>) {
  return run(returnSchema, input, ({ companyId, requestId, ...rest }) => purchasesService.postReturn(companyId, requestId, rest));
}

/** «أغلق الباقي» (purchase_claim_post): what will not come is claimed from the supplier. */
export async function postClaimAction(input: z.input<typeof claimSchema>) {
  return run(claimSchema, input, ({ companyId, ...rest }) => purchasesService.postClaim(companyId, rest));
}
/** The supplier's answer to a claim, all of it or a part (purchase_claim_settle). */
export async function settleClaimAction(input: z.input<typeof claimSettleSchema>) {
  return run(claimSettleSchema, input, ({ companyId, ...rest }) => purchasesService.settleClaim(companyId, rest));
}
/** «بيانات الاستيراد» (purchase_import_set): the same call twice is harmless, so it has no request id. */
export async function setImportAction(input: z.input<typeof importSchema>) {
  return run(importSchema, input, ({ companyId, ...rest }) => purchasesService.setImport(companyId, rest));
}
/** What the window «وزّع مصروفًا» opens with, and its search among the expenses that were not read. */
export async function distributionFormAction(input: z.input<typeof distributionFormSchema>) {
  return run(distributionFormSchema, input, ({ companyId, ...rest }) => purchasesService.distributionForm(companyId, rest));
}
export async function findExpensesAction(input: z.input<typeof expensePickSchema>) {
  return run(expensePickSchema, input, (d) => purchasesService.findExpenses(d.companyId, d.search));
}
/** «وزّع مصروفًا» and its edit (expense_distribution_post); its cancel (expense_distribution_cancel). */
export async function postDistributionAction(input: z.input<typeof distributionSchema>) {
  return run(distributionSchema, input, ({ companyId, ...rest }) => purchasesService.postDistribution(companyId, rest));
}
export async function cancelDistributionAction(input: z.input<typeof distributionCancelSchema>) {
  return run(distributionCancelSchema, input, (d) => purchasesService.cancelDistribution(d.companyId, d.distributionId, d.reason, d.requestId));
}
/** «ألغِ المطالبة» (purchase_claim_cancel). */
export async function cancelClaimAction(input: z.input<typeof claimCancelSchema>) {
  return run(claimCancelSchema, input, (d) => purchasesService.cancelClaim(d.companyId, d.claimId, d.reason, d.requestId));
}
/** «ألغِ التسوية» (purchase_claim_settlement_cancel): the last one of a claim. */
export async function cancelSettlementAction(input: z.input<typeof settlementCancelSchema>) {
  return run(settlementCancelSchema, input, (d) => purchasesService.cancelSettlement(d.companyId, d.settlementId, d.reason, d.requestId));
}

/** «سجّل مصروفًا جديدًا» (T013 PR 4b): what its form chooses from; the expense; a bill's cancel. */
export async function newExpenseFormAction(input: z.input<typeof companySchema>) {
  return run(companySchema, input, async (d) => ok(await purchasesService.newExpenseForm(d.companyId)));
}
export async function postImportExpenseAction(input: z.input<typeof importExpenseSchema>) {
  return run(importExpenseSchema, input, ({ companyId, ...rest }) => purchasesService.postImportExpense(companyId, rest));
}
export async function cancelImportExpenseAction(input: z.input<typeof importExpenseCancelSchema>) {
  return run(importExpenseCancelSchema, input, (d) => purchasesService.cancelImportExpense(d.companyId, d.expenseId, d.reason, d.requestId));
}
/** The documents of a distribution's expenses: their numbers, and whether a bill was paid. */
export async function expenseDocsAction(input: z.input<typeof expenseDocsSchema>) {
  return run(expenseDocsSchema, input, async (d) => ok(await purchasesService.expenseDocs(d.companyId, d.docs)));
}
/** «افتح صورة الإيصال» of a supplier's bill: a 60-second link, only when the caller reads the bill (RLS). */
export async function openBillAttachmentAction(input: z.input<typeof billSchema>) {
  return run(billSchema, input, async (d) => {
    const path = await purchasesService.billAttachmentPath(d.companyId, d.expenseId);
    return path ? purchasesService.signAttachment(path) : fail("NOT_FOUND");
  });
}

/** «سدّد المورد» (supplier_payment_post). */
export async function postSupplierPaymentAction(input: z.input<typeof paymentSchema>) {
  return run(paymentSchema, input, ({ companyId, ...rest }) => purchasesService.postPayment(companyId, rest));
}
/** One supplier's open debts for the payment form (report_ap_aging {supplier_id} items). */
export async function supplierDebtsAction(input: z.input<typeof supplierDebtsSchema>) {
  return run(supplierDebtsSchema, input, (d) => purchasesService.supplierDebts(d.companyId, d.supplierId));
}
/** «افتح صورة الإيصال» of a supplier payment: a 60-second link, only when the caller reads the payment (RLS). */
export async function openSupplierPaymentAttachmentAction(input: z.input<typeof paymentAttachmentSchema>) {
  return run(paymentAttachmentSchema, input, async (d) => {
    const path = await purchasesService.paymentAttachmentPath(d.companyId, d.voucherId);
    if (!path) return fail("NOT_FOUND");
    return purchasesService.signAttachment(path);
  });
}

/** Which of the picked items keep batches (the line then asks for the batch number and expiry). */
export async function itemFlagsAction(input: z.input<typeof itemFlagsSchema>) {
  return run(itemFlagsSchema, input, async (d) => ok(await purchasesService.itemFlags(d.companyId, d.itemIds)));
}
/** An order's lines for the invoice that receives it (RLS: the order is read with the purchases rights and cost view). */
export async function orderLinesAction(input: z.input<typeof orderReadSchema>) {
  return run(orderReadSchema, input, async (d) => {
    const o = await purchasesService.order(d.companyId, d.orderId);
    return o ? ok(o) : fail("NOT_FOUND");
  });
}

/** The batches of an item with stock in a warehouse (a goods return without an invoice names its batch). */
export async function itemBatchesAction(input: z.input<typeof itemBatchesSchema>) {
  return run(itemBatchesSchema, input, async (d) => ok(await purchasesService.itemBatches(d.companyId, d.itemId, d.warehouseId)));
}
