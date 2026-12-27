// The quote screen's rules, pure (T004 follow-ups Task 9): when a quote has run out, what may still change, where a conversion leads, and
// the server's answers of sales_quote_save / sales_quote_to_invoice as sentences. No clock here: "today" is the COMPANY's calendar day,
// worked out on the server (Review Focus 1: a quote that ends at midnight in Khartoum is judged the way sales_quote_to_invoice judges it).
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { parseUnits } from "@/lib/money/decimal-text";
import { AT_PARAM } from "@/lib/branch/current-branch";
import type { Currency, CustomerRow, QuoteDetail, QuoteStatus } from "@/types/sales";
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
 * form's own rule); anyone else finds it under «مسودات», which says where it is when the shell's branch is another than the quote's (`at`).
 */
export function afterConvertHref(companyId: string, invoiceId: string, can: { salesCreate: boolean; salesPost: boolean }, branchId?: string): string {
  return can.salesCreate && can.salesPost ? `/${companyId}/sales/new?draft=${invoiceId}` : `/${companyId}/sales/invoices?tab=drafts${branchId ? `&${AT_PARAM}=${branchId}` : ""}`;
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
  opts: { currency?: Currency; shown?: readonly string[];
    /** a screen with no line grid (the quote's page): a line's refusal is said in the banner, naming its item («الصنف»: …) */
    lineName?: (lineNo: number) => string | undefined } = {}): QuoteErrors {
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
    if (typeof e.line === "number") {
      out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
      if (opts.lineName) banner.push(`«${opts.lineName(e.line) ?? e.line}»: ${text}`);
    }
    else if (opts.shown?.includes(e.field)) out.fields[e.field] = out.fields[e.field] ? `${out.fields[e.field]} · ${text}` : text;
    else banner.push(text);
  }
  out.form = banner.length > 0 ? [...new Set(banner)].join(" · ") : te("VALIDATION_FAILED");
  return out;
}

/**
 * Where the invoice a quote became leads (Task 9 fix round 1): a posted one to its page; a draft to where it is continued (the sale form
 * for a member whose form posts, else the drafts list: afterConvertHref); a cancelled one nowhere (a posted one is told by its number, which a
 * draft never had): the quote stays converted for good
 * (quote_id is unique), so a new quote is written instead.
 */
export function convertedInvoice(companyId: string, inv: QuoteDetail["invoice"], can: { salesCreate: boolean; salesPost: boolean }, branchId?: string):
  { kind: "posted" | "draft"; href: string } | { kind: "cancelled" | "cancelledInvoice"; href: null } | null {
  if (!inv) return null;
  if (inv.status === "posted") return { kind: "posted", href: `/${companyId}/sales/invoices/${inv.id}` }; // branch-free: a model; QuoteView adds the branch to `href`
  if (inv.status === "draft") return { kind: "draft", href: afterConvertHref(companyId, inv.id, can, branchId) }; // branch-free: as above
  return { kind: inv.number === null ? "cancelled" : "cancelledInvoice", href: null };
}

/**
 * The lines quoted at a price other than their list price at the save (sales_quote_lines.list_price; null = the list had none). Converting
 * them keeps that price only for a member with pos.price.override: for anyone else the sale form's save puts the list price back (Task 9
 * fix round 1: said on the quote's page before converting).
 */
export function offListLines<L extends { price: string; listPrice: string | null }>(lines: L[]): L[] {
  return lines.filter((l) => l.listPrice === null || parseUnits(l.price, 4) !== parseUnits(l.listPrice, 4));
}

/**
 * The customers the quote form offers (Task 9 fix round 1): the active ones, plus the quote's own customer when he has been stopped since,
 * so the form keeps him (never a silent switch to the cash customer, or of the currency) and says why it cannot be saved for him.
 */
export function formCustomers(active: CustomerRow[], own: (CustomerRow & { isActive: boolean }) | null): { list: CustomerRow[]; inactiveId: string | null } {
  if (!own || own.isActive || active.some((c) => c.id === own.id)) return { list: active, inactiveId: null };
  const row: CustomerRow = { id: own.id, code: own.code, name: own.name, phone: own.phone, currency: own.currency, isCash: own.isCash, priceListId: own.priceListId };
  return { list: [...active, row], inactiveId: own.id };
}
