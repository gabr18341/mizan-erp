// The delivery RPCs' refusals as their screens show them (pure): the document errors of the stock screens (doc-errors.ts), with the deliveries' own sentences first.
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { isoToDisplay } from "@/lib/date/dates";
import { NO_ERRORS, docErrorsOf, valuesOf } from "../stock/doc-errors";
import type { DocErrors, FieldErr } from "../stock/doc-errors";

export type DeliveryErrorCtx = { /** an item's name by its id */ item?: (id: string) => string | undefined; /** the item of a sent line (1-based) */ line?: (n: number) => string | undefined; today?: string };

/** `td` = inventory.deliveries.errors, `te` = errors. The note's date is the documents' `doc_date` in the shared sentences. */
export function deliveryErrorsOf(td: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown> | undefined | null, ctx: DeliveryErrorCtx = {}): DocErrors {
  if (!res || res.ok) return NO_ERRORS;
  const d = (res.detail ?? {}) as Record<string, unknown> & { errors?: FieldErr[] };
  const say = (v: unknown) => String(v ?? "").replace(/(\.\d*?)0+$/, "$1").replace(/\.$/, "");
  if (res.code === "INSUFFICIENT_STOCK" && d.item_id) {
    return { ...NO_ERRORS, refusal: res, form: td("stock", { item: ctx.item?.(String(d.item_id)) ?? "", available: say(d.available), requested: say(d.requested) }) };
  }
  if (res.code === "EXPIRED_BATCH" && typeof d.expiry_date === "string") return { ...NO_ERRORS, refusal: res, form: td("expired", { date: isoToDisplay(d.expiry_date) }) };
  if (res.code === "IN_USE" && d.reason === "has_returns") return { ...NO_ERRORS, refusal: res, form: td("hasReturns") };
  const errors = res.code === "VALIDATION_FAILED" && Array.isArray(d.errors) ? d.errors : [];
  const own = errors.filter((e) => td.has(`${e.field}.${e.code}`));
  const rest = errors.filter((e) => !own.includes(e)).map((e) => (e.field === "note_date" ? { ...e, field: "doc_date" } : e));
  const out = docErrorsOf(te, own.length > 0 ? { ...res, detail: { ...d, errors: rest } } : { ...res, detail: { ...d, ...(errors.length > 0 ? { errors: rest } : {}) } }, false,
    { dateEditable: true, today: ctx.today, lineItem: (n) => ctx.line?.(n) ?? "" });
  const banner: string[] = [];
  for (const e of own) {
    const values = Object.fromEntries(Object.entries(valuesOf(e)).map(([k, v]) => [k, k.endsWith("_date") ? isoToDisplay(String(v)) : typeof v === "number" ? say(v) : v]));
    const text = td(`${e.field}.${e.code}`, values);
    if (e.line !== undefined) out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
    else if (e.field === "note_date") out.fields.doc_date = [out.fields.doc_date, text].filter(Boolean).join(" · ");
    else banner.push(text);
  }
  return banner.length > 0 ? { ...out, form: [...new Set(banner)].join(" · ") } : out;
}
