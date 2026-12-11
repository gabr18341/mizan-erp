// The quote screen's rules, pure (T004 follow-ups Task 9): when a quote has run out, what may still change, where a conversion leads, and
// the server's answers of sales_quote_save / sales_quote_to_invoice as sentences. No clock here: "today" is the COMPANY's calendar day,
// worked out on the server (Review Focus 1: a quote that ends at midnight in Khartoum is judged the way sales_quote_to_invoice judges it).
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import type { Currency, QuoteStatus } from "@/types/sales";
import { NO_SALES_ERRORS, salesValues } from "./sales-errors";
import type { SalesErrors } from "./sales-errors";

export { isExpired } from "../quote-rules";

/** Its items, prices and customer change while it is a draft or sent (the server's rule); after that only its status and dates. */
export function canEditLines(status: QuoteStatus): boolean {
  return status === "draft" || status === "sent";
}

/** sales_quote_to_invoice takes a draft, sent or accepted quote; a rejected one is reopened first, a converted one is done. */
export function canConvert(status: QuoteStatus): boolean {
  return status === "draft" || status === "sent" || status === "accepted";
}

/** The status buttons a quote offers (sales_quote_save {id, status}); converted is set by the conversion only. */
export function nextStatuses(status: QuoteStatus): ("sent" | "accepted" | "rejected")[] {
  switch (status) {
    case "draft": return ["sent", "accepted", "rejected"];
    case "sent": return ["accepted", "rejected"];
    case "accepted": return ["rejected"];
    case "rejected": return ["accepted"];
    default: return [];
  }
}

/**
 * After «حوّله إلى فاتورة»: the sale form continues the new draft for a member whose form can post it (salesCreate and salesPost, the
 * form's own rule); anyone else finds it under «مسودات».
 */
export function afterConvertHref(companyId: string, invoiceId: string, can: { salesCreate: boolean; salesPost: boolean }): string {
  return can.salesCreate && can.salesPost ? `/${companyId}/sales/new?draft=${invoiceId}` : `/${companyId}/sales/invoices?tab=drafts`;
}

export type QuoteErrors = SalesErrors & {
  /** valid_until/expired: the screen offers «مدّد الصلاحية» in place, then converts again */
  expired: boolean;
};

type FieldErr = { field: string; code: string; line?: number } & Record<string, unknown>;

/**
 * The messages of a failed quote result. `tq` = the "sales.quotes.errors" translator (a quote's own sentence wins: «احذفه من العرض»,
 * not «من الفاتورة»), `ts` = "sales.errors", `te` = "errors". Line errors go to `lines` (1-based), the fields the screen marks (`shown`)
 * to `fields`, everything else to the banner; never a raw code.
 */
export function quoteErrorsOf(tq: ErrorsTranslator, ts: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | null | undefined,
  opts: { currency?: Currency; shown?: readonly string[] } = {}): QuoteErrors {
  const none = { ...NO_SALES_ERRORS, expired: false };
  if (!result || result.ok) return none;
  const d = (result.detail ?? {}) as { status?: unknown; field?: unknown; errors?: FieldErr[] };
  if (result.code === "DOCUMENT_NOT_DRAFT") {
    const status = typeof d.status === "string" && tq.has(`notDraft.${d.status}`) ? d.status : "other";
    return { ...none, form: tq(`notDraft.${status}`), refusal: result };
  }
  if (result.code === "DUPLICATE" && d.field === "request_id") return { ...none, form: tq("duplicateRequest"), refusal: result };
  const errors = (Array.isArray(d.errors) ? d.errors : []).filter((e) => e && typeof e.field === "string" && typeof e.code === "string");
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) {
    return { ...none, form: errorMessage(te, result) ?? te("UNKNOWN"), refusal: result };
  }
  const out: QuoteErrors = { form: null, fields: {}, lines: {}, payments: {}, refusal: result, expired: false };
  const banner: string[] = [];
  for (const e of errors) {
    const key = `${e.field}.${e.code}`;
    const values = salesValues(e, opts.currency);
    // the quote's sentence, else the sales one (as salesFieldMessage; not imported, so the sale form's chunk keeps it inlined: sales/new budget)
    const text = tq.has(key) ? tq(key, values)
      : e.field === "unit_price" && e.code === "not_list_price" && (e.list_price === null || e.list_price === undefined) ? ts("unit_price.no_list_price")
      : ts.has(key) ? ts(key, values) : fieldMessage(te, e.field, e.code, values);
    if (e.field === "valid_until" && e.code === "expired") out.expired = true;
    if (typeof e.line === "number") out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
    else if (opts.shown?.includes(e.field)) out.fields[e.field] = out.fields[e.field] ? `${out.fields[e.field]} · ${text}` : text;
    else banner.push(text);
  }
  out.form = banner.length > 0 ? [...new Set(banner)].join(" · ") : te("VALIDATION_FAILED");
  return out;
}
