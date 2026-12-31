import { z } from "zod";
import { parseAmountInput } from "@/lib/money";

// Light UX-level validation shared by forms and Actions (TRD 08 §2). The RPCs stay the authority. Decimal fields are typed text:
// Arabic digits are accepted ("٢٤" -> "24") and the parsed value travels as an ASCII decimal string.

const text = (max: number) => z.string().trim().min(1).max(max);
const nullableText = (max: number) => z.union([z.string().trim().max(max), z.null()]).optional();

/** A decimal typed by a person: at most `scale` decimals, within [min, max]; output is an ASCII decimal string. */
export function decimalField(scale: number, opts: { min?: number; max?: number; positive?: boolean } = {}) {
  const min = opts.min ?? 0;
  const max = opts.max ?? 1e13;
  return z.string().trim().min(1).transform((s, ctx) => {
    const v = parseAmountInput(s);
    const decimals = v?.split(".")[1]?.length ?? 0;
    const n = v === null ? NaN : Number(v);
    if (v === null || decimals > scale || !(n >= min) || !(n <= max) || (opts.positive && n === 0)) {
      ctx.addIssue({ code: "custom", message: "invalid" });
      return z.NEVER;
    }
    // "-0" and "00012" are not worth sending: normalise through Number only for the sign of zero, keep digits as typed otherwise
    return v.replace(/^(-?)0+(?=\d)/, "$1");
  });
}

const barcode = z.string().trim().min(1).max(64).regex(/^[^\s\u0000-\u001f\u007f]+$/);

export const itemSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  code: text(60),
  nameAr: text(200),
  nameEn: nullableText(200),
  categoryId: z.union([z.uuid(), z.null()]).optional(),
  kind: z.enum(["stock", "service"]),
  baseUnitId: z.uuid(),
  priceCurrency: z.enum(["SDG", "USD"]),
  taxId: z.union([z.uuid(), z.null()]).optional(),
  trackBatches: z.boolean(),
  isWeighed: z.boolean(),
  scaleCode: z.union([z.string().trim().regex(/^[0-9]{1,12}$/), z.null()]).optional(),
  expiryAlertDays: z.number().int().min(0).max(3650).optional(),
  minStock: z.union([decimalField(6), z.null()]).optional(),
  isActive: z.boolean().optional(),
  // T009: the optional fields (null clears; the RPC checks and cleans each)
  saleUnitId: z.union([z.uuid(), z.null()]).optional(),
  purchaseUnitId: z.union([z.uuid(), z.null()]).optional(),
  isSellable: z.boolean().optional(),
  isPurchasable: z.boolean().optional(),
  minSalePrice: z.union([decimalField(4), z.null()]).optional(),
  reorderQty: z.union([decimalField(6), z.null()]).optional(),
  preferredSupplierId: z.union([z.uuid(), z.null()]).optional(),
  description: nullableText(2000),
  brand: nullableText(100),
  hsCode: nullableText(40),
  weightKg: z.union([decimalField(6), z.null()]).optional(),
  volumeM3: z.union([decimalField(6), z.null()]).optional(),
  units: z.array(z.object({ unitId: z.uuid(), factor: decimalField(6, { positive: true }), barcodes: z.array(barcode).max(20) })).min(1).max(30),
  prices: z.array(z.object({ priceListId: z.uuid(), unitId: z.uuid(), price: decimalField(4) })).max(1000).optional(),
});
export type ItemInput = z.infer<typeof itemSchema>;

/** T009: an item's image and its thumbnail, both made on the device (lib/inventory/item-image: kinds and sizes; the action reads their first bytes). */
export const itemImageSchema = z.object({ companyId: z.uuid(), itemId: z.uuid(), image: z.instanceof(File), thumb: z.instanceof(File) });
export const itemImageRemoveSchema = z.object({ companyId: z.uuid(), itemId: z.uuid() });
export type ItemImageInput = z.infer<typeof itemImageSchema>;

export const categorySchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  nameAr: text(120),
  nameEn: nullableText(120),
  parentId: z.union([z.uuid(), z.null()]).optional(),
  isActive: z.boolean().optional(),
});
export type CategoryInput = z.infer<typeof categorySchema>;

export const unitSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  nameAr: text(60),
  nameEn: nullableText(60),
  isActive: z.boolean().optional(),
  allowsFractions: z.boolean().optional(),
});
export type UnitInput = z.infer<typeof unitSchema>;

export const priceListSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  nameAr: text(120),
  nameEn: nullableText(120),
  isDefault: z.boolean().optional(),
  isActive: z.boolean().optional(),
});
export type PriceListInput = z.infer<typeof priceListSchema>;

export const branchPriceSchema = z.object({
  companyId: z.uuid(),
  branchId: z.uuid(),
  priceListId: z.uuid(),
  itemUnitId: z.uuid(),
  /** Empty text deletes the branch price. */
  price: z.union([z.literal("").transform(() => null), decimalField(4)]),
});
export type BranchPriceInput = z.infer<typeof branchPriceSchema>;

export const barcodeSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(), itemUnitId: z.uuid() });
export type BarcodeInput = z.infer<typeof barcodeSchema>;

export const bulkPriceSchema = z.object({
  companyId: z.uuid(),
  priceListId: z.uuid(),
  categoryId: z.uuid().optional(),
  /** -90 .. 500, at most 4 decimals (the RPC's range). */
  percent: decimalField(4, { min: -90, max: 500 }),
  /** R40 / DB I-5: one id per confirmation, the same on a retry after an unknown outcome (the RPC then answers the first result). */
  requestId: z.uuid().optional(),
});
export type BulkPriceInput = z.infer<typeof bulkPriceSchema>;

export const priceScopeSchema = z.object({ companyId: z.uuid(), priceListId: z.uuid(), categoryId: z.uuid().optional() });

/** One import row as the RPC takes it: text values only, the keys of the template. */
export const IMPORT_MAX_ROWS = 2000;
const importRows = z.array(z.record(z.string(), z.string())).min(1).max(IMPORT_MAX_ROWS);
export const importValidateSchema = z.object({ companyId: z.uuid(), rows: importRows });
export type ImportValidateInput = z.infer<typeof importValidateSchema>;
export const importApplySchema = z.object({
  companyId: z.uuid(),
  rows: importRows,
  requestId: z.uuid(),
  fileName: z.string().trim().max(200).optional(),
});
export type ImportApplyInput = z.infer<typeof importApplySchema>;

export const lookupQuerySchema = z.object({
  company: z.uuid(),
  q: z.string().trim().min(1).max(100),
  branch: z.uuid().optional(),
  list: z.uuid().optional(),
  use: z.enum(["sale", "purchase"]).optional(),
});

// ====================================================================== stock documents (T003 Task 9b)
// The screens read quantities with parseQuantity (R41a) and send plain ASCII decimals; these schemas only refuse what is malformed.
// Every rule of the documents (scope, stock, versions, approvals) is the RPC's.

/** A plain decimal quantity: digits, at most one ".", at most 6 decimals (numeric(20,6)). */
const qty = (opts: { zero?: boolean } = {}) => z.string().trim().regex(/^\d{1,14}(\.\d{1,6})?$/).refine((v) => opts.zero || Number(v) > 0, { message: "invalid" });
const note = z.string().trim().max(400);
const optionalNote = z.union([note, z.literal("")]).optional().transform((v) => (v ? v : undefined));

/**
 * The document date (owner decision O32): an ISO day, sent only when it is in the past (the editors leave today out). Only its size is
 * limited here: a malformed or impossible date is the database's own `doc_date.invalid`, which the screen shows under the date field
 * (a zod refusal would only say «invalid_format» on a field the screen does not know). Empty = no date.
 */
const docDate = z.string().max(40).optional().transform((v) => (v ? v : undefined));

export const transferSaveSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  requestId: z.uuid().optional(),
  sourceWarehouseId: z.uuid(),
  destWarehouseId: z.uuid(),
  note: optionalNote,
  /** the SEND date */
  docDate,
  staged: z.boolean().optional(),
  lines: z.array(z.object({ itemId: z.uuid(), unitId: z.uuid(), qty: qty(), batchId: z.uuid().optional(), note: optionalNote })).min(1).max(200),
});
export type TransferSaveInput = z.infer<typeof transferSaveSchema>;

export const transferIdSchema = z.object({ companyId: z.uuid(), transferId: z.uuid() });
export type TransferIdInput = z.infer<typeof transferIdSchema>;
/** Send: the transfer's updated_at as the page read it (optional), so a draft changed meanwhile is not sent unseen (m-e). */
export const transferSendSchema = transferIdSchema.extend({ expectedUpdatedAt: z.string().max(40).optional() });
export type TransferSendInput = z.infer<typeof transferSendSchema>;

export const transferCancelSchema = transferIdSchema.extend({ reason: optionalNote });
export type TransferCancelInput = z.infer<typeof transferCancelSchema>;

export const transferReceiveSchema = transferIdSchema.extend({
  requestId: z.uuid(),
  /** the RECEIVE date (the object form of the RPC's p_lines) */
  docDate,
  /** Every line of the transfer, each with the quantity actually received (0 allowed); a short line carries a note. */
  lines: z.array(z.object({ lineId: z.uuid(), qtyReceived: qty({ zero: true }), note: optionalNote })).min(1).max(200),
  approvalToken: z.string().min(10).max(200).optional(),
});
export type TransferReceiveInput = z.infer<typeof transferReceiveSchema>;

export const countStartSchema = z.object({
  companyId: z.uuid(),
  warehouseId: z.uuid(),
  requestId: z.uuid(),
  note: optionalNote,
  categoryId: z.uuid().optional(),
  itemIds: z.array(z.uuid()).min(1).max(2000).optional(),
});
export type CountStartInput = z.infer<typeof countStartSchema>;

export const countRecordSchema = z.object({
  companyId: z.uuid(),
  countId: z.uuid(),
  requestId: z.uuid(),
  /** Base unit, at most 500 per call (the RPC's limit). */
  lines: z.array(z.object({ itemId: z.uuid(), batchId: z.uuid().optional(), countedQty: qty({ zero: true }) })).min(1).max(500),
});
export type CountRecordInput = z.infer<typeof countRecordSchema>;

export const countIdSchema = z.object({ companyId: z.uuid(), countId: z.uuid() });
export type CountIdInput = z.infer<typeof countIdSchema>;
export const countCancelSchema = countIdSchema.extend({ reason: optionalNote });
export type CountCancelInput = z.infer<typeof countCancelSchema>;

const adjustmentReason = z.enum(["expired", "damaged", "lost", "other"]);
export const adjustmentSaveSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  requestId: z.uuid().optional(),
  warehouseId: z.uuid(),
  reason: adjustmentReason,
  note: optionalNote,
  docDate,
  lines: z.array(z.object({
    itemId: z.uuid(), unitId: z.uuid(), qty: qty(), batchId: z.uuid().optional(), reason: adjustmentReason.optional(), note: optionalNote,
  })).min(1).max(200),
});
export type AdjustmentSaveInput = z.infer<typeof adjustmentSaveSchema>;

export const adjustmentIdSchema = z.object({ companyId: z.uuid(), adjustmentId: z.uuid() });
export const adjustmentCancelSchema = adjustmentIdSchema.extend({ reason: optionalNote });
export type AdjustmentCancelInput = z.infer<typeof adjustmentCancelSchema>;

export const adjustmentPostSchema = adjustmentIdSchema.extend({
  /** The version shown with the lines (read together). Own session: sent as {version}; with a token it is checked after a refusal. */
  version: z.number().int().min(1),
  requestId: z.uuid(),
  approvalToken: z.string().min(10).max(200).optional(),
});
export type AdjustmentPostInput = z.infer<typeof adjustmentPostSchema>;

export const adjustmentReverseSchema = adjustmentIdSchema.extend({
  reason: z.string().trim().min(1).max(400),
  requestId: z.uuid(),
  approvalToken: z.string().min(10).max(200).optional(),
});
export type AdjustmentReverseInput = z.infer<typeof adjustmentReverseSchema>;

/**
 * A manager's PIN for one document (approval_request_v2). The permission follows the document type on the server (never chosen by
 * the browser); the reason is one of the RPCs' own: post-v<n> (write-off post of version n), reverse, transfer_shortage.
 */
export const approvalRequestSchema = z.object({
  companyId: z.uuid(),
  approverMemberId: z.uuid(),
  pin: z.string().min(1).max(32),
  context: z.discriminatedUnion("type", [
    z.object({ type: z.literal("stock_write_off"), id: z.uuid(), reason: z.union([z.string().regex(/^post-v[1-9]\d{0,8}$/), z.literal("reverse")]) }),
    z.object({ type: z.literal("stock_transfer"), id: z.uuid(), reason: z.literal("transfer_shortage") }),
  ]),
});
export type ApprovalRequestInput = z.infer<typeof approvalRequestSchema>;

/** Opening stock: the RPC's row keys, text as typed (the RPC validates every value); 1..1000 rows (R28/R29). */
export const OPENING_MAX_ROWS = 1000;
const openingRow = z.object({
  warehouse_code: z.string().trim().max(60),
  item_code: z.string().trim().max(60),
  unit: z.string().trim().max(60),
  qty: z.string().trim().max(40),
  unit_cost: z.string().trim().max(40),
  batch_no: z.string().trim().max(60).optional(),
  expiry_date: z.string().trim().max(10).optional(),
});
export const openingValidateSchema = z.object({ companyId: z.uuid(), rows: z.array(openingRow).min(1).max(OPENING_MAX_ROWS) });
export type OpeningValidateInput = z.infer<typeof openingValidateSchema>;
export const openingApplySchema = openingValidateSchema.extend({ requestId: z.uuid() });
export type OpeningApplyInput = z.infer<typeof openingApplySchema>;
export const openingUndoSchema = z.object({ companyId: z.uuid(), openingId: z.uuid(), reason: z.string().trim().min(1).max(400) });
export type OpeningUndoInput = z.infer<typeof openingUndoSchema>;

// ---------------------------------------------------------------- deliveries (T012)
const deliveredQty = z.string().regex(/^\d{1,14}(\.\d{1,6})?$/);
export const deliveryNoteSchema = z.object({
  companyId: z.uuid(), requestId: z.uuid(), invoiceId: z.uuid(), warehouseId: z.uuid(), noteDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
  receiverName: z.string().trim().max(120).optional().transform((s) => s || undefined), notes: z.string().trim().max(400).optional().transform((s) => s || undefined),
  lines: z.array(z.object({ invoiceLineId: z.uuid(), qty: deliveredQty, batches: z.array(z.object({ batchId: z.uuid(), qty: deliveredQty })).min(1).max(50).optional() })).min(1).max(200),
});
export const deliveryReverseSchema = z.object({ companyId: z.uuid(), noteId: z.uuid(), reason: z.string().trim().min(1).max(400), requestId: z.uuid() });
// ---------------------------------------------------------------- receipts of purchases (T013)
const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
export const receiptNoteSchema = z.object({
  companyId: z.uuid(), requestId: z.uuid(), invoiceId: z.uuid(), warehouseId: z.uuid(), by: z.uuid().optional(), noteDate: day.optional(),
  deliveredBy: z.string().trim().max(120).optional().transform((s) => s || undefined), notes: z.string().trim().max(400).optional().transform((s) => s || undefined),
  lines: z.array(z.object({ invoiceLineId: z.uuid(), unitId: z.uuid(), qty: deliveredQty, batchNo: z.string().trim().min(1).max(60).optional(), expiryDate: day.optional() })).min(1).max(200),
});
export const receiptReverseSchema = deliveryReverseSchema;
export const receiptRequestQuerySchema = z.object({ company: z.uuid(), invoice: z.uuid(), request: z.uuid() });
export const availableQuerySchema = z.object({ company: z.uuid(), items: z.array(z.uuid()).min(1).max(200), warehouses: z.array(z.uuid()).min(1).max(20) });

export const itemStockQuerySchema = z.object({ company: z.uuid(), item: z.uuid(), warehouse: z.uuid() });

// ---------------------------------------------------------------- inventory settings (T003 9c)
export const OVERRIDABLE = ["inventory.cost.view", "inventory.items.manage", "inventory.prices.manage", "pos.price.override", "sales.discount.approve", "inventory.voucher.post", "inventory.delivery.post", "inventory.receipt.post"] as const;
export const permissionOverrideSchema = z.object({
  companyId: z.uuid(), role: z.string().regex(/^[a-z_]{1,40}$/), permission: z.enum(OVERRIDABLE), granted: z.boolean(),
});
export const negativeStockSchema = z.object({ companyId: z.uuid(), allowed: z.boolean() });

// ====================================================================== manual stock vouchers (side task SV)
// Like the write-off schemas: only what is malformed is refused here; direction, reasons, accounts, cost rules and stock are the RPCs'.
const unitCost = z.string().trim().regex(/^\d{1,14}(\.\d{1,6})?$/);
const isoDay = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
export const voucherDirection = z.enum(["issue", "receipt"]);

export const voucherSaveSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  requestId: z.uuid().optional(),
  direction: voucherDirection,
  warehouseId: z.uuid(),
  reasonId: z.uuid(),
  note: optionalNote,
  docDate,
  lines: z.array(z.object({
    itemId: z.uuid(), unitId: z.uuid(), qty: qty(), note: optionalNote,
    /** issue: a batch (none = the oldest expiry first, at posting) */
    batchId: z.uuid().optional(),
    /** receipt of a batch-tracked item */
    batchNo: z.string().trim().min(1).max(60).optional(), expiryDate: isoDay.optional(),
    /** receipt, cost holders only (the RPC refuses it for anyone else): per ENTERED unit */
    unitCost: unitCost.optional(),
  })).min(1).max(200),
});
export type VoucherSaveInput = z.infer<typeof voucherSaveSchema>;

export const voucherIdSchema = z.object({ companyId: z.uuid(), voucherId: z.uuid() });
export const voucherPostSchema = voucherIdSchema.extend({ requestId: z.uuid() });
export type VoucherPostInput = z.infer<typeof voucherPostSchema>;
export const voucherCancelSchema = voucherIdSchema.extend({ reason: optionalNote });
export type VoucherCancelInput = z.infer<typeof voucherCancelSchema>;

/** A reason: create needs direction and the Arabic name; an edit sends only what changed. accountId null clears the account. */
export const voucherReasonSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  direction: voucherDirection.optional(),
  nameAr: z.string().trim().min(1).max(80).optional(),
  nameEn: z.union([z.string().trim().max(80), z.null()]).optional(),
  accountId: z.union([z.uuid(), z.null()]).optional(),
  isActive: z.boolean().optional(),
}).refine((v) => (v.id ? true : !!v.direction && !!v.nameAr), { message: "required", path: ["nameAr"] });
export type VoucherReasonInput = z.infer<typeof voucherReasonSchema>;

export const itemCostQuerySchema = z.object({ company: z.uuid(), item: z.uuid() });
