// The pure half of the document errors (no React): a failed result -> the form sentence plus the messages of each field, line and row.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { isoToDisplay } from "@/lib/date/dates";
import { PERIOD_CLOSED_ON } from "./doc-date";

export type FieldErr = { field: string; code: string; line?: number; row?: number } & Record<string, unknown>;

/** the extra keys of a field error as message values (fraction_base_qty: unit, qty, base_unit, base_qty) */
export const valuesOf = (e: Record<string, unknown>) =>
  Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))) as Record<string, string | number>;

export type DocErrors = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; rows: Record<number, Record<string, string>> };
export const NO_ERRORS: DocErrors = { form: null, fields: {}, lines: {}, rows: {} };

/** Turns a failed result into the form-level sentence plus the messages of each field, line (1-based) and row (1-based). */
export function docErrorsOf(te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null, network?: boolean): DocErrors {
  if (network) return { ...NO_ERRORS, form: te("network") };
  if (!result || result.ok) return NO_ERRORS;
  const errors = ((result.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []);
  const out: DocErrors = { form: errorMessage(te, result), fields: {}, lines: {}, rows: {} };
  // a closed period names the DOCUMENT's day (O32) and is shown on the date field too (a dialog without that field shows it as the banner)
  const closed = result.code === "PERIOD_CLOSED" ? (result.detail as { date?: unknown } | undefined)?.date : undefined;
  if (typeof closed === "string" && isoToDisplay(closed)) {
    out.form = te(PERIOD_CLOSED_ON, { date: isoToDisplay(closed) });
    out.fields.doc_date = out.form;
  }
  for (const e of errors) {
    const text = fieldMessage(te, e.field, e.code, valuesOf(e));
    if (e.line !== undefined) out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
    else if (e.row !== undefined) (out.rows[e.row] ??= {})[e.field] = text;
    else out.fields[e.field] = text;
  }
  // a validation error that no field on the screen shows is said at the form level
  if (result.code === "VALIDATION_FAILED" && errors.length > 0 && out.form === te("VALIDATION_FAILED")) {
    const first = errors.find((e) => e.line === undefined && e.row === undefined);
    if (first) out.form = fieldMessage(te, first.field, first.code, valuesOf(first));
  }
  return out;
}
