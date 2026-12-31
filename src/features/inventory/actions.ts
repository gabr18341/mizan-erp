"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { inventoryService, settingsService, stockService } from "./service";
import {
  barcodeSchema, branchPriceSchema, bulkPriceSchema, categorySchema, importApplySchema, importValidateSchema, itemSchema, priceListSchema, unitSchema, negativeStockSchema, permissionOverrideSchema,
} from "./schemas";
import {
  deliveryNoteSchema, deliveryReverseSchema, receiptNoteSchema, receiptReverseSchema, adjustmentCancelSchema, adjustmentPostSchema, adjustmentReverseSchema, adjustmentSaveSchema, approvalRequestSchema, countCancelSchema, countIdSchema,
  countRecordSchema, countStartSchema, openingApplySchema, openingUndoSchema, openingValidateSchema, transferCancelSchema, transferSendSchema,
  transferReceiveSchema, transferSaveSchema, voucherCancelSchema, voucherPostSchema, voucherReasonSchema, voucherSaveSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then session, then exactly one service call. Not exported (a "use server" module may only
// export async functions).
async function run<S extends z.ZodType, T = Json>(
  schema: S,
  input: unknown,
  call: (data: z.output<S>) => Promise<ActionResult<T>>,
): Promise<ActionResult<T>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await inventoryService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

export async function saveItemAction(input: z.input<typeof itemSchema>) {
  return run(itemSchema, input, inventoryService.saveItem);
}
export async function generateBarcodeAction(input: z.input<typeof barcodeSchema>) {
  return run(barcodeSchema, input, inventoryService.generateBarcode);
}
export async function saveCategoryAction(input: z.input<typeof categorySchema>) {
  return run(categorySchema, input, inventoryService.saveCategory);
}
export async function saveUnitAction(input: z.input<typeof unitSchema>) {
  return run(unitSchema, input, inventoryService.saveUnit);
}
export async function savePriceListAction(input: z.input<typeof priceListSchema>) {
  return run(priceListSchema, input, inventoryService.savePriceList);
}
export async function setBranchPriceAction(input: z.input<typeof branchPriceSchema>) {
  return run(branchPriceSchema, input, inventoryService.setBranchPrice);
}
export async function bulkPriceAction(input: z.input<typeof bulkPriceSchema>) {
  return run(bulkPriceSchema, input, inventoryService.bulkPrice);
}
export async function validateImportAction(input: z.input<typeof importValidateSchema>) {
  return run(importValidateSchema, input, inventoryService.validateImport);
}
export async function importItemsAction(input: z.input<typeof importApplySchema>) {
  return run(importApplySchema, input, inventoryService.applyImport);
}

// ---------------------------------------------------------------- deliveries (T012)
export async function postDeliveryAction(input: z.input<typeof deliveryNoteSchema>) {
  return run(deliveryNoteSchema, input, stockService.postDelivery);
}
export async function reverseDeliveryAction(input: z.input<typeof deliveryReverseSchema>) {
  return run(deliveryReverseSchema, input, stockService.reverseDelivery);
}
// ---------------------------------------------------------------- receipts of purchases (T013)
export async function postReceiptAction(input: z.input<typeof receiptNoteSchema>) {
  return run(receiptNoteSchema, input, async (note) =>
    note.by && note.by !== (await inventoryService.currentUserId()) ? fail("NOT_AUTHENTICATED", { reason: "other_user" }) : stockService.postReceipt(note));
}
export async function reverseReceiptAction(input: z.input<typeof receiptReverseSchema>) {
  return run(receiptReverseSchema, input, stockService.reverseReceipt);
}

// ---------------------------------------------------------------- stock documents (T003 Task 9b)
export async function saveTransferAction(input: z.input<typeof transferSaveSchema>) {
  return run(transferSaveSchema, input, stockService.saveTransfer);
}
export async function sendTransferAction(input: z.input<typeof transferSendSchema>) {
  return run(transferSendSchema, input, stockService.sendTransfer);
}
export async function receiveTransferAction(input: z.input<typeof transferReceiveSchema>) {
  return run(transferReceiveSchema, input, stockService.receiveTransfer);
}
export async function cancelTransferAction(input: z.input<typeof transferCancelSchema>) {
  return run(transferCancelSchema, input, stockService.cancelTransfer);
}
export async function startCountAction(input: z.input<typeof countStartSchema>) {
  return run(countStartSchema, input, stockService.startCount);
}
export async function recordCountAction(input: z.input<typeof countRecordSchema>) {
  return run(countRecordSchema, input, stockService.recordCount);
}
export async function submitCountAction(input: z.input<typeof countIdSchema>) {
  return run(countIdSchema, input, stockService.submitCount);
}
export async function postCountAction(input: z.input<typeof countIdSchema>) {
  return run(countIdSchema, input, stockService.postCount);
}
export async function cancelCountAction(input: z.input<typeof countCancelSchema>) {
  return run(countCancelSchema, input, stockService.cancelCount);
}
export async function saveAdjustmentAction(input: z.input<typeof adjustmentSaveSchema>) {
  return run(adjustmentSaveSchema, input, stockService.saveAdjustment);
}
export async function cancelAdjustmentAction(input: z.input<typeof adjustmentCancelSchema>) {
  return run(adjustmentCancelSchema, input, stockService.cancelAdjustment);
}
export async function postAdjustmentAction(input: z.input<typeof adjustmentPostSchema>) {
  return run(adjustmentPostSchema, input, stockService.postAdjustment);
}
export async function reverseAdjustmentAction(input: z.input<typeof adjustmentReverseSchema>) {
  return run(adjustmentReverseSchema, input, stockService.reverseAdjustment);
}
// ---------------------------------------------------------------- manual stock vouchers (side task SV): the RPCs decide every rule
export async function saveVoucherAction(input: z.input<typeof voucherSaveSchema>) {
  return run(voucherSaveSchema, input, stockService.saveVoucher);
}
export async function postVoucherAction(input: z.input<typeof voucherPostSchema>) {
  return run(voucherPostSchema, input, stockService.postVoucher);
}
export async function cancelVoucherAction(input: z.input<typeof voucherCancelSchema>) {
  return run(voucherCancelSchema, input, stockService.cancelVoucher);
}
/** A reason of the vouchers (owner / accountant: accounting.settings.manage, checked by the RPC). */
export async function saveVoucherReasonAction(input: z.input<typeof voucherReasonSchema>) {
  return run(voucherReasonSchema, input, stockService.saveVoucherReason);
}
/** The PIN is never logged: it travels only to approval_request_v2 (TRD 03 §2). */
export async function requestApprovalAction(input: z.input<typeof approvalRequestSchema>) {
  return run(approvalRequestSchema, input, stockService.requestApproval);
}
export async function validateOpeningAction(input: z.input<typeof openingValidateSchema>) {
  return run(openingValidateSchema, input, stockService.validateOpening);
}
export async function applyOpeningAction(input: z.input<typeof openingApplySchema>) {
  return run(openingApplySchema, input, stockService.applyOpening);
}
export async function undoOpeningAction(input: z.input<typeof openingUndoSchema>) {
  return run(openingUndoSchema, input, stockService.undoOpening);
}
/** The count review (R46, T014): what the post will change and which tills to check, read again just before posting. Quantities only. */
export async function countReviewAction(input: z.input<typeof countIdSchema>) {
  return run(countIdSchema, input, (i) => stockService.countReview(i.companyId, i.countId));
}

// ---------------------------------------------------------------- inventory settings (T003 9c): owner only, the RPCs decide and audit
export async function setInventoryPermissionAction(input: z.input<typeof permissionOverrideSchema>) {
  return run(permissionOverrideSchema, input, settingsService.setPermission);
}
export async function setNegativeStockAction(input: z.input<typeof negativeStockSchema>) {
  return run(negativeStockSchema, input, settingsService.setNegativeStock);
}
