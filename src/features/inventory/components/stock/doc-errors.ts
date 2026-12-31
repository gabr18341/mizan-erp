// The pure half of the document errors (no React): a failed result -> the form sentence plus the messages of each field, line and row.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { isoToDisplay } from "@/lib/date/dates";
import { isLineDateError, lineDateValues, PERIOD_CLOSED_DATE, PERIOD_CLOSED_ON } from "./doc-date";

export type FieldErr = { field: string; code: string; line?: number; row?: number } & Record<string, unknown>;

/** the extra keys of a field error as message values (fraction_base_qty: unit, qty, base_unit, base_qty) */
export const valuesOf = (e: Record<string, unknown>) =>
  Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))) as Record<string, string | number>;

export type DocErrors = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; rows: Record<number, Record<string, string>>;
  /** the server's refusal the form sentence says: its fix action travels with it (nav N3, ErrorAlert `refusal`) */
  refusal?: ActionResult<unknown> | null };
export const NO_ERRORS: DocErrors = { form: null, fields: {}, lines: {}, rows: {} };

/**
 * What a screen tells the mapping about itself: `dateEditable` = the person can change the document's date here (an editor, or the
 * post / send / receive dialog of a draft), so a date refusal is also marked on the date field and a closed period offers another date;
 * `lineItem` gives the item name of a line (1-based) for the sentences that name it (before_count, before_opening).
 */
export type DocErrorOpts = { dateEditable?: boolean; lineItem?: (line: number) => string;
  /** the company's day from the server: the first allowed day a sentence suggests is never after it */ today?: string;
  /** names a warehouse by id (the destination of an auto-received send is named in its refusals) */ warehouse?: (id: string) => string | undefined };

/**
 * Turns a failed result into the form-level sentence plus the messages of each field, line (1-based) and row (1-based). The per-line date
 * refusals (a posted count or an opening balance is later than the date) are not line errors: they are said on the DATE, naming the item.
 */
export function docErrorsOf(te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null, network?: boolean, opts: DocErrorOpts = {}): DocErrors {
  if (network) return { ...NO_ERRORS, form: te("network") };
  if (!result || result.ok) return NO_ERRORS;
  const errors = ((result.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []);
  const out: DocErrors = { form: errorMessage(te, result), fields: {}, lines: {}, rows: {}, refusal: result };
  // a closed period names the DOCUMENT's day (O32) and is shown on the date field too (a dialog without that field shows it as the banner)
  const closed = result.code === "PERIOD_CLOSED" ? (result.detail as { date?: unknown } | undefined)?.date : undefined;
  if (typeof closed === "string" && isoToDisplay(closed)) {
    out.form = te(opts.dateEditable ? PERIOD_CLOSED_ON : PERIOD_CLOSED_DATE, { date: isoToDisplay(closed) });
    if (opts.dateEditable) out.fields.doc_date = out.form;
  }
  const dateLines: string[] = [];
  for (const e of errors) {
    if (isLineDateError(e.field, e.code)) {
      dateLines.push(te(`fieldAt.doc_date.${e.code}`, lineDateValues(e, e.line !== undefined ? opts.lineItem?.(e.line) ?? "" : "", { today: opts.today, warehouse: opts.warehouse })));
      continue;
    }
    // a screen with no date to change (cancel, reversal) meets these only when the clock or zone moved: say that, not «receive before send»
    if (!opts.dateEditable && e.field === "doc_date" && (e.code === "before_send" || e.code === "before_original")) {
      out.fields.doc_date = te("dateClock");
      if (out.form === te("VALIDATION_FAILED")) out.form = out.fields.doc_date;
      continue;
    }
    const text = fieldMessage(te, e.field, e.code, valuesOf(e));
    if (e.line !== undefined) out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
    else if (e.row !== undefined) (out.rows[e.row] ??= {})[e.field] = text;
    else out.fields[e.field] = text;
  }
  if (dateLines.length > 0) {
    const text = [out.fields.doc_date, ...dateLines].filter(Boolean).join(" · ");
    out.fields.doc_date = text;
    if (out.form === te("VALIDATION_FAILED")) out.form = text;
  }
  // a validation error that no field on the screen shows is said at the form level
  if (result.code === "VALIDATION_FAILED" && errors.length > 0 && out.form === te("VALIDATION_FAILED")) {
    const first = errors.find((e) => e.line === undefined && e.row === undefined);
    if (first) out.form = fieldMessage(te, first.field, first.code, valuesOf(first));
  }
  return out;
}
