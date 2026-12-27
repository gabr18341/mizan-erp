import type { ActionResult } from "./result";

/** The part of a next-intl translator (namespace "errors") the mapping needs; client and server translators both fit. */
export type ErrorsTranslator = { (key: string, values?: Record<string, string | number>): string; has(key: string): boolean };

type Detail = { errors?: ({ field: string; code: string } & Record<string, unknown>)[]; reason?: string; code?: string; field?: string } & Record<string, unknown> | undefined;

/**
 * The extra keys of an error (e.g. applied, batch_count) as message values: strings and numbers; a list of strings (e.g. the document
 * numbers of IN_USE fractions_in_use) as `<key>` joined with ", " and `<key>_count`.
 */
function valuesOf(e: Record<string, unknown>): Record<string, string | number> {
  const out: Record<string, string | number> = {};
  for (const [k, v] of Object.entries(e)) {
    if (k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number")) out[k] = v;
    else if (Array.isArray(v) && v.every((x) => typeof x === "string")) { out[k] = v.join(", "); out[`${k}_count`] = v.length; }
  }
  return out;
}

/**
 * Banner text for a failed result (design system voice: what happened, what to do); null when the result is ok.
 * Order: the cost-restricted refusal (INSUFFICIENT_PERMISSION with detail.code "cost_restricted"), an approver who does not cover the branch (INVALID_APPROVER with detail.reason "approver_branch"), a plan limit, the reason of IN_USE, a validation error no form field can show (errors.form.<field>.<code>, e.g.
 * a report's from.after_to or a missing fiscal year), else the error code's own sentence. Shared by useErrorMessages
 * (client forms) and server pages that show an RPC error (reports).
 */
export function errorMessage(t: ErrorsTranslator, result: ActionResult<unknown> | undefined): string | null {
  if (!result || result.ok) return null;
  const detail = result.detail as Detail;
  if (result.code === "INSUFFICIENT_PERMISSION" && detail?.code === "cost_restricted") return t("costRestricted");
  if (result.code === "INVALID_APPROVER" && detail?.reason === "approver_branch") return t("approverBranch");
  if (result.code === "UNKNOWN" && detail?.reason === "network") return t("network");
  if (detail?.reason === "reauthenticate") return t("reauthenticate");
  // a limit that has a sentence of its own (one person's invitations, the project's e-mails)
  if (result.code === "RATE_LIMITED" && detail?.reason && t.has(`rateLimited.${detail.reason}`)) return t(`rateLimited.${detail.reason}`, valuesOf(detail));
  const limit = detail?.errors?.find((e) => e.code === "limit" && t.has(`limit.${e.field}`));
  if (limit) return t(`limit.${limit.field}`);
  // T003 Task 9a: the catalog's IN_USE answers carry {field, reason}; a sentence for the pair wins over one for the reason alone
  // (a category's has_children is not an account's).
  // `kind` says which documents when they have a sentence of their own (a saved purchase that goes into the warehouse, T013)
  if (result.code === "IN_USE" && detail?.kind && t.has(`inUse.${detail.field}.${detail.reason}_${detail.kind}`)) return t(`inUse.${detail.field}.${detail.reason}_${detail.kind}`, valuesOf(detail));
  if (result.code === "IN_USE" && detail?.field && detail?.reason && t.has(`inUse.${detail.field}.${detail.reason}`)) {
    return t(`inUse.${detail.field}.${detail.reason}`, valuesOf(detail));
  }
  // the same reason on another kind of document (a receipt settles a debt's entry, not an invoice): `inUse.<document_type>.<reason>`
  if (result.code === "IN_USE" && typeof detail?.document_type === "string" && detail?.reason && t.has(`inUse.${detail.document_type}.${detail.reason}`)) {
    return t(`inUse.${detail.document_type}.${detail.reason}`);
  }
  if (result.code === "IN_USE" && detail?.reason && t.has(`inUse.${detail.reason}`)) return t(`inUse.${detail.reason}`);
  // DUPLICATE names what clashed (code, scale code, barcode, name) when the field has a sentence.
  if (result.code === "DUPLICATE" && detail?.field && t.has(`duplicate.${detail.field}`)) return t(`duplicate.${detail.field}`, valuesOf(detail));
  const formLevel = detail?.errors?.find((e) => t.has(`form.${e.field}.${e.code}`));
  // the error's own details fill the sentence (e.g. «{applied} من {batch_count}»); a sentence without them ignores them
  if (formLevel) return t(`form.${formLevel.field}.${formLevel.code}`, valuesOf(formLevel));
  return t(result.code);
}

/**
 * Message of one field error {field, code} (nested names like `units[1].factor` lose their indexes: `units.factor`). A sentence
 * for the field and code (`fieldAt.<field>.<code>`) wins over the code's general one (`field.<code>`); unknown codes get the
 * generic "invalid" sentence, never a raw code.
 */
export function fieldMessage(t: ErrorsTranslator, field: string, code: string, values: Record<string, string | number> = {}): string {
  const path = field.replace(/\[\d+\]/g, "");
  if (t.has(`fieldAt.${path}.${code}`)) return t(`fieldAt.${path}.${code}`, values);
  if (t.has(`field.${code}`)) return t(`field.${code}`, values);
  return t("field.invalid");
}
