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
  units: z.array(z.object({ unitId: z.uuid(), factor: decimalField(6, { positive: true }), barcodes: z.array(barcode).max(20) })).min(1).max(30),
  prices: z.array(z.object({ priceListId: z.uuid(), unitId: z.uuid(), price: decimalField(4) })).max(1000).optional(),
});
export type ItemInput = z.infer<typeof itemSchema>;

export const categorySchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  nameAr: text(120),
  nameEn: nullableText(120),
  parentId: z.union([z.uuid(), z.null()]).optional(),
  isActive: z.boolean().optional(),
});
export type CategoryInput = z.infer<typeof categorySchema>;

export const unitSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  nameAr: text(60),
  nameEn: nullableText(60),
  isActive: z.boolean().optional(),
});
export type UnitInput = z.infer<typeof unitSchema>;

export const priceListSchema = z.object({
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

export const barcodeSchema = z.object({ companyId: z.uuid(), itemUnitId: z.uuid() });
export type BarcodeInput = z.infer<typeof barcodeSchema>;

export const bulkPriceSchema = z.object({
  companyId: z.uuid(),
  priceListId: z.uuid(),
  categoryId: z.uuid().optional(),
  /** -90 .. 500, at most 4 decimals (the RPC's range). */
  percent: decimalField(4, { min: -90, max: 500 }),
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
});
