// The server's answers of the purchase RPCs as the forms show them: the sales mapping (field and line sentences, the figures formatted)
// read from the "purchases.errors" namespace, plus the refusals only purchases raise (T005 Task 11, carries 4–6). Never a raw code.
import { NO_SALES_ERRORS, salesErrorsOf, salesValues } from "@/features/sales/components/sales-errors";
import type { SalesErrors } from "@/features/sales/components/sales-errors";
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import type { Currency } from "@/types/purchases";

export type PurchaseErrors = SalesErrors;
export const NO_PURCHASE_ERRORS = NO_SALES_ERRORS;

type Detail = Record<string, unknown> & { reason?: unknown; field?: unknown; permission?: unknown; errors?: unknown };

/** The banner of a refusal the sales mapping does not know, or null to let it decide. */
function purchaseCode(tp: ErrorsTranslator, result: Exclude<ActionResult<unknown>, { ok: true }>, currency: Currency, itemName?: (id: string) => string | undefined): string | null {
  const d = (result.detail ?? {}) as Detail;
  const values = salesValues(d, currency);
  const item = typeof d.item_id === "string" ? itemName?.(d.item_id) ?? "" : "";
  switch (result.code) {
    case "INSUFFICIENT_PERMISSION":
      // q8: every purchase figure is cost; a member whose cost view was withdrawn is told who can (carry 8)
      if (d.permission === "inventory.cost.view") return tp("code.costView");
      if (typeof d.permission === "string" && d.permission.startsWith("purchases.") && tp.has(`code.permission.${d.permission.replace(/\./g, "_")}`)) {
        return tp(`code.permission.${d.permission.replace(/\./g, "_")}`);
      }
      return null;
    case "IN_USE":
      // the cancel of a posted invoice (20270120000004 J): returns on it, a payment on it, or its goods already gone
      if (typeof d.reason === "string" && tp.has(`inUse.${d.reason}`)) return tp(`inUse.${d.reason}`, { ...values, item });
      return null;
    case "INSUFFICIENT_BATCH_QTY":
      return tp("code.batchQty", { ...values, item });
    case "INSUFFICIENT_STOCK":
      return tp("code.stock", { ...values, item });
    case "BATCH_REQUIRED":
      return tp("code.batchRequired", { item });
    case "DUPLICATE":
      if (d.field === "request_id") return tp("code.duplicateRequest");
      return null;
    case "PERIOD_CLOSED":
      return tp("code.periodClosed");
  }
  return null;
}

/**
 * The messages of a failed purchase result. `tp` = the "purchases.errors" translator, `te` = the "errors" translator. Field errors with a
 * line go to `lines` (1-based), payments to `payments`, the fields this screen shows to `fields`, the rest to the banner.
 */
export function purchaseErrorsOf(tp: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null,
  opts: { currency?: Currency; shown?: readonly string[]; itemName?: (id: string) => string | undefined } = {}): PurchaseErrors {
  if (!result || result.ok) return NO_PURCHASE_ERRORS;
  const own = purchaseCode(tp, result, opts.currency ?? "SDG", opts.itemName);
  if (own) return { ...NO_PURCHASE_ERRORS, form: own, refusal: result };
  return salesErrorsOf(tp, te, result, opts);
}

/** A success warning (ORDER_QTY_EXCEEDED, NEGATIVE_STOCK…) by its code, with its figures; an unknown code gets the generic sentence. */
export function purchaseWarning(tp: ErrorsTranslator, w: { code: string; detail?: unknown }): string {
  const values = salesValues((w.detail ?? {}) as Record<string, unknown>);
  return /^[A-Z_]+$/.test(w.code) && tp.has(`warning.${w.code}`) ? tp(`warning.${w.code}`, values) : tp("warning.other");
}

/** The plain banner of any failed result (lists and buttons that show one sentence). */
export function purchaseMessage(tp: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null): string | null {
  if (!result || result.ok) return null;
  return purchaseErrorsOf(tp, te, result).form ?? errorMessage(te, result);
}

/**
 * The fix a refusal names that needs the record's id the screen knows (FixLink alone has none): a stopped supplier ⇒ his page («فعّل
 * المورد», carry 3); a goods return the credit notes brought to zero ⇒ the write-off screen (carry 5). null = let FixLink decide.
 */
export function recordFix(result: ActionResult<unknown> | null | undefined, ids: { supplierId?: string }): import("@/lib/nav/fix-links").FixRef | null {
  if (!result || result.ok) return null;
  // a batch the sales already took part of (Review Focus 3): the item's page shows its batches and stock
  if (result.code === "INSUFFICIENT_BATCH_QTY") {
    const item = (result.detail as { item_id?: unknown } | undefined)?.item_id;
    return typeof item === "string" ? { id: "item", recordId: item } : null;
  }
  if (result.code !== "VALIDATION_FAILED") return null;
  const errors = ((result.detail as { errors?: { field?: string; code?: string }[] } | undefined)?.errors ?? []);
  if (ids.supplierId && errors.some((e) => e.field === "supplier_id" && e.code === "inactive")) return { id: "supplier", recordId: ids.supplierId };
  if (errors.some((e) => e.field === "total" && e.code === "not_positive")) return { id: "writeOffs" };
  return null;
}
