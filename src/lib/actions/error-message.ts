import type { ActionResult } from "./result";

/** The part of a next-intl translator (namespace "errors") the mapping needs; client and server translators both fit. */
export type ErrorsTranslator = { (key: string, values?: Record<string, string | number>): string; has(key: string): boolean };

type Detail = { errors?: ({ field: string; code: string } & Record<string, unknown>)[]; reason?: string; code?: string } | undefined;

/** The extra keys of an error (e.g. applied, batch_count) as message values: strings and numbers only. */
function valuesOf(e: Record<string, unknown>): Record<string, string | number> {
  const out: Record<string, string | number> = {};
  for (const [k, v] of Object.entries(e)) {
    if (k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number")) out[k] = v;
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
  const limit = detail?.errors?.find((e) => e.code === "limit" && t.has(`limit.${e.field}`));
  if (limit) return t(`limit.${limit.field}`);
  if (result.code === "IN_USE" && detail?.reason && t.has(`inUse.${detail.reason}`)) return t(`inUse.${detail.reason}`);
  const formLevel = detail?.errors?.find((e) => t.has(`form.${e.field}.${e.code}`));
  // the error's own details fill the sentence (e.g. «{applied} من {batch_count}»); a sentence without them ignores them
  if (formLevel) return t(`form.${formLevel.field}.${formLevel.code}`, valuesOf(formLevel));
  return t(result.code);
}
