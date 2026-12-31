// The server's answers of the purchase RPCs as the forms show them: the field and line sentences with their figures formatted, read from the
// "purchases.errors" namespace, plus the refusals only purchases raise (T005 Task 11, carries 4–6). Never a raw code. The same shape as the
// sales mapping, kept apart from it (fix round 1, M-10): the sales one pulls the sale form's model into every purchase page.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { negativeCash } from "@/lib/actions/negative-cash";
import type { ActionResult } from "@/lib/actions/result";
import type { Currency } from "@/types/purchases";
import { day, money, qty } from "./format";

export type PurchaseErrors = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; payments: Record<number, string>;
  /** the server's refusal these sentences say: its fix action travels with it (FixLink `refusal`) */
  refusal?: ActionResult<unknown> | null };
export const NO_PURCHASE_ERRORS: PurchaseErrors = { form: null, fields: {}, lines: {}, payments: {} };

type FieldErr = { field: string; code: string; line?: number } & Record<string, unknown>;
const MONEY = new Set(["total", "paid", "max", "expected", "balance", "open", "allocated", "owed", "surplus"]);
const QTY = new Set(["available", "requested", "returned", "returnable", "received", "ordered", "awaited"]);

/** The extra keys of an error as message values: money formatted in the document's currency, quantities grouped, the rest as it is. */
export function purchaseValues(e: Record<string, unknown>, currency: Currency = "SDG"): Record<string, string | number> {
  const out: Record<string, string | number> = {};
  for (const [k, v] of Object.entries(e)) {
    if (k === "field" || k === "code" || k === "errors") continue;
    if (typeof v !== "string" && typeof v !== "number") continue;
    out[k] = k === "note_date" || k === "date" ? day(String(v)) : MONEY.has(k) ? money(v, currency) : QTY.has(k) ? qty(v) : v;
  }
  return out;
}

type Detail = Record<string, unknown> & { reason?: unknown; field?: unknown; permission?: unknown; errors?: unknown };

/** The banner of a refusal the sales mapping does not know, or null to let it decide. */
function purchaseCode(tp: ErrorsTranslator, result: Exclude<ActionResult<unknown>, { ok: true }>, currency: Currency, itemName?: (id: string) => string | undefined): string | null {
  const d = (result.detail ?? {}) as Detail;
  const values = purchaseValues(d, currency);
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
    case "DRAFT_NOT_OWN":
      return tp("DRAFT_NOT_OWN");
    case "DOCUMENT_NOT_DRAFT":
      if (d.status === "cancelled") return tp("code.draftCancelled");
      if (d.status === "posted" && typeof d.number === "string") return tp("code.postedByOther", { number: d.number });
      return tp("code.notDraft");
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
  const errors = ((result.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []).filter((e) => e && typeof e.field === "string" && typeof e.code === "string");
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) return { ...NO_PURCHASE_ERRORS, form: errorMessage(te, result) ?? te("UNKNOWN"), refusal: result };
  const out: PurchaseErrors = { form: null, fields: {}, lines: {}, payments: {}, refusal: result };
  const banner: string[] = [];
  const add = (rec: Record<string | number, string>, k: string | number, text: string) => { rec[k] = rec[k] ? `${rec[k]} · ${text}` : text; };
  for (const e of errors) {
    // a sentence of the purchases namespace (`purchases.errors.<field>.<code>`) wins; else the shared field sentence
    const values = purchaseValues(e, opts.currency);
    // the field unit_cost reads its sentence under `price` (final fix wave): a cost field name in every page's client messages tripped the
    // cost-leak guard of e2e/vouchers-db.spec.ts, the same mapping voucher-model.ts uses for stock vouchers (unit_cost -> cost)
    // T013: a line's own warehouse, apart from the document's
    const key = `${e.field === "unit_cost" ? "price" : e.field === "warehouse_id" && typeof e.line === "number" ? "line_warehouse" : e.field}.${e.code}`;
    // T013: `reason` says why the lines are refused, where the code alone is the word an older page has for it (`draft`: only a saved invoice stands in the way; `settled`: the claim that does was answered)
    const own = typeof e.reason === "string" ? [`${key}_${e.reason}${e.draft === true ? "_draft" : e.settled === true ? "_settled" : ""}`, `${key}_${e.reason}`].find((k) => tp.has(k)) : undefined;
    if (own && Array.isArray(e.numbers)) values.numbers = e.numbers.join(", ");
    const text = own ? tp(own, values) : tp.has(key) ? tp(key, values) : fieldMessage(te, e.field, e.code, values);
    if (e.field === "payments" && typeof e.line === "number") add(out.payments, e.line, text);
    else if (typeof e.line === "number") add(out.lines, e.line, text);
    else if (opts.shown?.includes(e.field)) add(out.fields, e.field, text);
    else banner.push(text);
  }
  // he was asked whether the box may go below zero, and went back: nothing was recorded, and what he can do
  out.form = negativeCash(result) ? errorMessage(te, result) : banner.length > 0 ? [...new Set(banner)].join(" · ") : te("VALIDATION_FAILED");
  return out;
}

/** A success warning (ORDER_QTY_EXCEEDED, NEGATIVE_STOCK…) by its code, with its figures; an unknown code gets the generic sentence. */
export function purchaseWarning(tp: ErrorsTranslator, w: { code: string; detail?: unknown }): string {
  const values = purchaseValues((w.detail ?? {}) as Record<string, unknown>);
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
