// The server's answers of the sales RPCs as the forms show them (E4-I2), pure: a failed result -> the banner, the messages of the
// fields, of each item line (1-based) and of each payment (1-based), with the figures the server sent (money and quantities formatted).
// A sentence of the sales namespace (`sales.errors.<field>.<code>`) wins; else the shared field sentence (errors.fieldAt / errors.field);
// never a raw code. The success warnings (I3) are said the same way.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { negativeCash } from "@/lib/actions/negative-cash";
import type { ActionResult } from "@/lib/actions/result";
import type { Currency } from "@/types/sales";
import { money, qty } from "./format";
import { creditRefusal } from "./sale-model";

export type SalesErrors = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; payments: Record<number, string>;
  /** the server's refusal these sentences say: its fix action travels with it (nav N3, FixLink `refusal`) */
  refusal?: ActionResult<unknown> | null };
export const NO_SALES_ERRORS: SalesErrors = { form: null, fields: {}, lines: {}, payments: {} };

type FieldErr = { field: string; code: string; line?: number } & Record<string, unknown>;

const MONEY = new Set(["total", "paid", "max", "expected", "list_price", "limit", "balance", "new_amount", "open"]);
const QTY = new Set(["available", "requested", "sold", "returned", "returnable"]);

/** The extra keys of an error as message values: money formatted in the document's currency, quantities grouped, dates as they are. */
export function salesValues(e: Record<string, unknown>, currency: Currency = "SDG"): Record<string, string | number> {
  const out: Record<string, string | number> = {};
  for (const [k, v] of Object.entries(e)) {
    if (k === "field" || k === "code" || k === "context" || k === "errors") continue;
    if (typeof v !== "string" && typeof v !== "number") continue;
    out[k] = MONEY.has(k) ? money(v, currency) : QTY.has(k) ? qty(v) : v;
  }
  return out;
}

export type SalesErrorOpts = {
  currency?: Currency;
  /** the fields this screen marks itself (others are said in the banner) */
  shown?: readonly string[];
  /** an item's name by id (INSUFFICIENT_STOCK names the item) */
  itemName?: (itemId: string) => string | undefined;
};

/** One field error's sentence. */
export function salesFieldMessage(ts: ErrorsTranslator, te: ErrorsTranslator, e: FieldErr, currency?: Currency): string {
  const values = salesValues(e, currency);
  // not_list_price {list_price: null}: the list has no price at all for the unit
  if (e.field === "unit_price" && e.code === "not_list_price" && (e.list_price === null || e.list_price === undefined)) return ts("unit_price.no_list_price");
  if (ts.has(`${e.field}.${e.code}`)) return ts(`${e.field}.${e.code}`, values);
  return fieldMessage(te, e.field, e.code, values);
}

/** The banner of a refusal that is not a field error (the figures of a credit or stock refusal, an approval that no longer fits). */
function codeMessage(ts: ErrorsTranslator, te: ErrorsTranslator, result: Exclude<ActionResult<unknown>, { ok: true }>, opts: SalesErrorOpts): string {
  const d = (result.detail ?? {}) as Record<string, unknown>;
  const cur = opts.currency ?? "SDG";
  switch (result.code) {
    case "CREDIT_LIMIT_EXCEEDED":
      if (d.overdue === true) return ts("code.creditOverdue", salesValues(d, cur));
      if (d.limit !== null && d.limit !== undefined) {
        // he owes nothing: this sale alone is above the limit; «collect first» would be a dead end (nav round N1, review I1)
        const r = creditRefusal(d as { limit: number; balance?: number; overdue?: boolean });
        if (r.alone) return ts("code.creditAlone", { ...salesValues(d, cur), room: money(r.room ?? "0", cur) });
        return ts("code.creditLimit", salesValues(d, cur));
      }
      break;
    case "INSUFFICIENT_STOCK": {
      const name = typeof d.item_id === "string" ? opts.itemName?.(d.item_id) : undefined;
      if (name && d.available !== undefined && d.requested !== undefined) return ts("code.stock", { ...salesValues(d, cur), item: name });
      break;
    }
    case "APPROVAL_REQUIRED": {
      // T009: the lines under their item's lowest price, alone or beside a discount over the branch's limit: one approval, both said
      const low = (Array.isArray(d.min_price_lines) ? d.min_price_lines as { line: number; item_id: string; min_price: number | string; net_price: number | string }[] : [])
        .map((x) => ts("code.minPriceLine", { item: opts.itemName?.(x.item_id) ?? ts("code.minPriceItem", { line: x.line }), net: money(String(x.net_price), cur), min: money(String(x.min_price), cur) }));
      const minText = low.length > 0 ? ts("code.minPriceApproval", { lines: low.join(" · ") }) : "";
      if (d.reason === "min_price" && minText) return minText;
      if (d.reason === "discount" && d.effective_pct !== undefined) return ts("code.discountApproval", { effective_pct: qty(String(d.effective_pct)), max_discount_pct: qty(String(d.max_discount_pct ?? 0)) }) + (minText ? ` ${minText}` : "");
      break;
    }
    case "INVALID_APPROVER":
      if (d.reason !== "approver_branch") return ts("code.approvalStale");
      break;
    case "DRAFT_NOT_OWN":
      // S7: the server refuses a replace of another member's draft; who can is in the sentence
      return ts("DRAFT_NOT_OWN");
    case "DOCUMENT_NOT_DRAFT":
      // R1-I-1: another user posted or cancelled the draft, or saved it between this save and this post
      if (d.by === "other" && d.status === "posted") return ts(d.same === true ? "code.postedByOtherSame" : d.same === false ? "code.postedByOtherChanged" : "code.postedByOther", { number: typeof d.number === "string" ? d.number : "" });
      if (d.by === "changed") return ts("code.postedChanged", { number: typeof d.number === "string" ? d.number : "" });
      if (d.status === "cancelled") return ts("code.draftCancelled");
      return ts("code.notDraft");
  }
  return errorMessage(te, result) ?? te("UNKNOWN");
}

/**
 * The messages of a failed sales result. `ts` = the "sales.errors" translator, `te` = the "errors" translator. Payment errors
 * ({field:'payments', line}) go to `payments`, other errors with a line to `lines`, the rest to `fields`; a field this screen does not
 * show (`opts.shown`) is said in the banner, so nothing is silently dropped.
 */
export function salesErrorsOf(ts: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null, opts: SalesErrorOpts = {}): SalesErrors {
  if (!result || result.ok) return NO_SALES_ERRORS;
  const errors = ((result.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []).filter((e) => e && typeof e.field === "string" && typeof e.code === "string");
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) return { ...NO_SALES_ERRORS, form: codeMessage(ts, te, result, opts), refusal: result };
  const out: SalesErrors = { form: null, fields: {}, lines: {}, payments: {}, refusal: result };
  const banner: string[] = [];
  const add = (rec: Record<string | number, string>, k: string | number, text: string) => { rec[k] = rec[k] ? `${rec[k]} · ${text}` : text; };
  for (const e of errors) {
    const text = salesFieldMessage(ts, te, e, opts.currency);
    if (e.field === "payments" && typeof e.line === "number") add(out.payments, e.line, text);
    else if (typeof e.line === "number") add(out.lines, e.line, text);
    else if (opts.shown?.includes(e.field)) add(out.fields, e.field, text);
    else banner.push(text);
  }
  // he was asked whether the box may go below zero, and went back: nothing was recorded, and what he can do
  out.form = negativeCash(result) ? errorMessage(te, result) : banner.length > 0 ? [...new Set(banner)].join(" · ") : te("VALIDATION_FAILED");
  return out;
}

/** A success warning (I3) by its code; an unknown code gets the generic sentence, never the raw code. */
export function salesWarningMessage(ts: ErrorsTranslator, code: string): string {
  return /^[A-Z_]+$/.test(code) && ts.has(`warning.${code}`) ? ts(`warning.${code}`) : ts("warning.other");
}
