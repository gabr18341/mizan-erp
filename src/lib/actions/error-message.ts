import type { ActionResult } from "./result";

/** The part of a next-intl translator (namespace "errors") the mapping needs; client and server translators both fit. */
export type ErrorsTranslator = { (key: string): string; has(key: string): boolean };

type Detail = { errors?: { field: string; code: string }[]; reason?: string } | undefined;

/**
 * Banner text for a failed result (design system voice: what happened, what to do); null when the result is ok.
 * Order: a plan limit, the reason of IN_USE, a validation error no form field can show (errors.form.<field>.<code>, e.g.
 * a report's from.after_to or a missing fiscal year), else the error code's own sentence. Shared by useErrorMessages
 * (client forms) and server pages that show an RPC error (reports).
 */
export function errorMessage(t: ErrorsTranslator, result: ActionResult<unknown> | undefined): string | null {
  if (!result || result.ok) return null;
  const detail = result.detail as Detail;
  const limit = detail?.errors?.find((e) => e.code === "limit" && t.has(`limit.${e.field}`));
  if (limit) return t(`limit.${limit.field}`);
  if (result.code === "IN_USE" && detail?.reason && t.has(`inUse.${detail.reason}`)) return t(`inUse.${detail.reason}`);
  const formLevel = detail?.errors?.find((e) => t.has(`form.${e.field}.${e.code}`));
  if (formLevel) return t(`form.${formLevel.field}.${formLevel.code}`);
  return t(result.code);
}
