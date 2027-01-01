// What a refused expense of an import says, each beside its field (T013 PR 4b): the sentences of `purchases.newExpense.errors`. Loaded with the form, or with a bill's cancel.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { day } from "./format";

type Err = { field: string; code: string } & Record<string, unknown>;
export type NewExpenseErrors = { form: string | null; fields: Record<string, string>; /** the first open day, when the one chosen is closed */ firstOpen?: string; refusal: ActionResult<unknown> | null };
export const NO_NEW_EXPENSE_ERRORS: NewExpenseErrors = { form: null, fields: {}, refusal: null };
/** the fields the form shows; what is refused of any other is said above it */
const SHOWN = new Set(["account_id", "cash_account_id", "supplier_id", "amount", "tax_amount", "exchange_rate", "expense_date", "document_date", "due_date", "reference", "description"]);

export function newExpenseErrorsOf(t: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown>): NewExpenseErrors {
  if (result.ok) return NO_NEW_EXPENSE_ERRORS;
  const d = (result.detail ?? {}) as { errors?: Err[]; reason?: unknown; has_settlements?: unknown };
  // a bill's cancel: something holds it, or today is closed
  if (result.code === "IN_USE" && (d.reason === "has_settlements" || d.has_settlements)) return { ...NO_NEW_EXPENSE_ERRORS, form: t("has_settlements"), refusal: result };
  if (result.code === "PERIOD_CLOSED") return { ...NO_NEW_EXPENSE_ERRORS, form: t("todayClosed"), refusal: result };
  const errors = (Array.isArray(d.errors) ? d.errors : []).filter((e) => e && t.has(`${e.field}.${e.code}`));
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) return { ...NO_NEW_EXPENSE_ERRORS, form: errorMessage(te, result) ?? te("UNKNOWN"), refusal: result };
  const out: NewExpenseErrors = { form: null, fields: {}, refusal: result };
  const rest: string[] = [];
  for (const e of errors) {
    const text = t(e.code === "period_closed" && !e.first_open ? "expense_date.period_closed_none" : `${e.field}.${e.code}`,
      { ...(typeof e.first_open === "string" ? { first_open: day(e.first_open) } : {}), ...(typeof e.bill_date === "string" ? { bill_date: day(e.bill_date) } : {}), ...(Array.isArray(e.numbers) ? { numbers: e.numbers.join(", ") } : {}) });
    if (SHOWN.has(e.field)) out.fields[e.field] = text; else rest.push(text);
    if (typeof e.first_open === "string") out.firstOpen = e.first_open;
  }
  return { ...out, form: rest.length > 0 ? [...new Set(rest)].join(" · ") : null };
}
