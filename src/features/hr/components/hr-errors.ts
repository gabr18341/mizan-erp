// The server's answers of the HR RPCs as the screens show them (T005 Task 12): field and row sentences from the "hr.errors" namespace,
// the refusals only HR raises (IN_USE has_deductions, a payroll right, a run that changed), then the shared sentences. Never a raw code.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { negativeCash } from "@/lib/actions/negative-cash";
import type { ActionResult } from "@/lib/actions/result";
import { day, money } from "@/features/sales/components/format";

export type HrErrors = {
  form: string | null; fields: Record<string, string>;
  /** row errors (attendance, imports), by the 1-based row the server names */
  rows: Record<number, string>;
  refusal?: ActionResult<unknown> | null;
};
export const NO_HR_ERRORS: HrErrors = { form: null, fields: {}, rows: {} };

type FieldErr = { field: string; code: string; row?: number } & Record<string, unknown>;
const MONEY = new Set(["net", "amount", "available", "max_amount"]);
/** the days the identity rules name (M4: after_hire {hired_on}, before_birth {date_of_birth}), shown as the client's own check shows them */
const DAYS = new Set(["hired_on", "date_of_birth"]);

function values(e: Record<string, unknown>): Record<string, string | number> {
  const out: Record<string, string | number> = {};
  for (const [k, v] of Object.entries(e)) {
    if (k === "field" || k === "code" || k === "errors") continue;
    // days used are whole days (a numeric(6,1) column): an integer for the ICU plural (fix round 1)
    if (k === "used" && (typeof v === "number" || typeof v === "string")) out[k] = Math.trunc(Number(v));
    else if (DAYS.has(k) && typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v)) out[k] = day(v);
    else if (typeof v === "number" || typeof v === "string") out[k] = MONEY.has(k) && k !== "available" ? money(v) : v;
    else if (Array.isArray(v)) out[k] = v.length;
  }
  return out;
}

/** The banner of a refusal the shared mapping does not say well for HR, or null. */
function hrCode(th: ErrorsTranslator, r: Exclude<ActionResult<unknown>, { ok: true }>): string | null {
  const d = (r.detail ?? {}) as Record<string, unknown>;
  switch (r.code) {
    case "INSUFFICIENT_PERMISSION":
      if (typeof d.permission === "string" && d.permission.startsWith("hr.")) return th(`permission.${d.permission.replace(/\./g, "_")}`);
      return null;
    case "IN_USE":
      if (d.reason === "has_deductions") return th("inUse.has_deductions");
      return null;
    case "DUPLICATE":
      if (d.field === "request_id") return th("duplicateRequest");
      if (d.field === "month" || d.field === "run_id") return th("duplicateRun");
      if (typeof d.field === "string" && th.has(`duplicate.${d.field}`)) return th(`duplicate.${d.field}`);
      return null;
    case "DOCUMENT_NOT_DRAFT":
      return th("notDraft");
    case "BRANCH_OUT_OF_SCOPE":
      return th("branchScope");
    case "RATE_LIMITED":
      // M4 (20270121000004 H): too many identity numbers already held, for a member who does not cover every branch; retry_after in seconds
      if (d.reason === "identity_duplicates") {
        const s = Number(d.retry_after);
        return th("rateLimited.identity_duplicates", { minutes: Number.isFinite(s) && s > 0 ? Math.ceil(s / 60) : 60 });
      }
      return null;
  }
  return null;
}

/**
 * The messages of a failed HR result. `th` = the "hr.errors" translator, `te` = the "errors" translator. Row errors go to `rows`, the fields
 * the screen shows to `fields`, the rest to the banner.
 */
export function hrErrorsOf(th: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null, shown: readonly string[] = []): HrErrors {
  if (!result || result.ok) return NO_HR_ERRORS;
  const own = hrCode(th, result);
  if (own) return { ...NO_HR_ERRORS, form: own, refusal: result };
  const errors = ((result.detail as { errors?: FieldErr[] } | undefined)?.errors ?? []).filter((e) => e && typeof e.field === "string" && typeof e.code === "string");
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) return { ...NO_HR_ERRORS, form: errorMessage(te, result) ?? te("UNKNOWN"), refusal: result };
  const out: HrErrors = { form: null, fields: {}, rows: {}, refusal: result };
  const banner: string[] = [];
  for (const e of errors) {
    const text = th.has(`${e.field}.${e.code}`) ? th(`${e.field}.${e.code}`, values(e)) : fieldMessage(te, e.field, e.code, values(e));
    if (typeof e.row === "number") out.rows[e.row] = out.rows[e.row] ? `${out.rows[e.row]} · ${text}` : text;
    else if (shown.includes(e.field)) out.fields[e.field] = out.fields[e.field] ? `${out.fields[e.field]} · ${text}` : text;
    else banner.push(text);
  }
  // he was asked whether the box may go below zero, and went back: nothing was recorded, and what he can do
  out.form = negativeCash(result) ? errorMessage(te, result) : banner.length > 0 ? [...new Set(banner)].join(" · ") : Object.keys(out.rows).length > 0 ? th("rowsRefused", { count: Object.keys(out.rows).length }) : te("VALIDATION_FAILED");
  return out;
}

/** One sentence for a failed result (buttons and dialogs that show one line). */
export function hrMessage(th: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | undefined | null): string | null {
  if (!result || result.ok) return null;
  return hrErrorsOf(th, te, result).form;
}
