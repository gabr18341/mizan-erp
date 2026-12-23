// customer_upsert / customer_deactivate refusals as the customers screen says them (nav round N1), pure. Every code the two RPCs raise
// (migration 20270112000001: VALIDATION_FAILED {errors:[{field, code}]}, DUPLICATE {field:'code'}, NOT_FOUND, BRANCH_OUT_OF_SCOPE,
// IN_USE {field?, reason:'cash_customer'|'has_entries'}; M5, 20270121000005: the cash customer's type and legal identifiers) has a customer
// sentence; anything else falls back to the shared one.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";

export type CustomerErrors = { form: string | null; fields: Record<string, string> };

const camel = (s: string) => s.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

/**
 * `tc` = the "sales.customers.errors" translator, `te` = "errors". Field errors go to `fields` (camelCase, the form's names) and, for a
 * field the form does not show (`shown`), to the banner, so nothing is dropped.
 */
export function customerErrorsOf(tc: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown> | undefined, shown?: readonly string[]): CustomerErrors {
  if (!res || res.ok) return { form: null, fields: {} };
  const d = (res.detail ?? {}) as { errors?: { field: string; code: string }[]; field?: string; reason?: string };
  switch (res.code) {
    case "DUPLICATE":
      return { form: null, fields: { code: tc("duplicateCode") } };
    case "IN_USE":
      // M5: the cash customer is always an individual without a tax number, registration or national ID
      if (d.reason === "cash_customer" && ["customer_type", "tax_number", "commercial_registration", "national_id", "passport_no"].includes(d.field ?? "")) {
        return { form: tc("cashIdentity"), fields: {} };
      }
      if (d.reason === "cash_customer") return { form: tc("cashCustomer"), fields: {} };
      if (d.reason === "has_entries") return { form: null, fields: { currency: tc("currencyHasEntries") } };
      break;
    case "BRANCH_OUT_OF_SCOPE":
      return { form: tc("branchScope"), fields: {} };
    case "NOT_FOUND":
      return { form: tc("notFound"), fields: {} };
    case "VALIDATION_FAILED": {
      const fields: Record<string, string> = {};
      const hidden: string[] = [];
      for (const e of d.errors ?? []) {
        const name = camel(e.field);
        const text = tc.has(`field.${name}`) ? tc(`field.${name}`) : fieldMessage(te, e.field, e.code);
        if (!shown || shown.includes(name)) fields[name] ??= text;
        else hidden.push(text);
      }
      if (Object.keys(fields).length > 0 || hidden.length > 0) return { form: hidden.length > 0 ? [...new Set(hidden)].join(" · ") : null, fields };
      break;
    }
  }
  return { form: errorMessage(te, res) ?? te("UNKNOWN"), fields: {} };
}
