"use client";

import { useTranslations } from "next-intl";
import type { ActionResult } from "@/lib/actions/result";

const camel = (s: string) => s.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

type FieldError = { field: string; code: string; line?: number; row?: number };
type Detail = { errors?: FieldError[]; field?: string; reason?: string } | undefined;

/** Maps an ActionResult to human messages (design system voice: what happened, what to do). */
export function useErrorMessages() {
  const t = useTranslations("errors");

  /** Banner text for a failed result; null when the result is ok. */
  const message = (result: ActionResult<unknown> | undefined): string | null => {
    if (!result || result.ok) return null;
    const detail = result.detail as Detail;
    // A plan limit is not a bad field: say what to do (e.g. max_branches reached).
    const limit = detail?.errors?.find((e) => e.code === "limit" && t.has(`limit.${e.field}`));
    if (limit) return t(`limit.${limit.field}`);
    // IN_USE says why (system account, has entries, mapped, has children, balance not zero).
    if (result.code === "IN_USE" && detail?.reason && t.has(`inUse.${detail.reason}`)) return t(`inUse.${detail.reason}`);
    // A validation error that no form field can show (no fiscal period, a full chart, a closed year...) gets its own sentence.
    const formLevel = detail?.errors?.find((e) => t.has(`form.${e.field}.${e.code}`));
    if (formLevel) return t(`form.${formLevel.field}.${formLevel.code}`);
    return t(result.code);
  };

  /**
   * Per-field messages from VALIDATION_FAILED / DUPLICATE details, keyed by the camelCase form field. Errors of one line
   * of a document (journal lines, opening rows) are also keyed `line.<n>.<field>` / `row.<n>.<field>` (1-based).
   */
  const fieldErrors = (result: ActionResult<unknown> | undefined): Record<string, string> => {
    if (!result || result.ok) return {};
    const detail = result.detail as Detail;
    const out: Record<string, string> = {};
    for (const e of detail?.errors ?? []) {
      const text = t.has(`field.${e.code}`) ? t(`field.${e.code}`) : t("field.invalid");
      const field = camel(e.field);
      if (e.line !== undefined) out[`line.${e.line}.${field}`] = text;
      else if (e.row !== undefined) out[`row.${e.row}.${field}`] = text;
      else out[field] = text;
    }
    if (result.code === "DUPLICATE" && detail?.field) out[camel(detail.field)] = t("DUPLICATE");
    return out;
  };

  return { message, fieldErrors, network: t("network") };
}
