"use client";

import { useTranslations } from "next-intl";
import type { ActionResult } from "@/lib/actions/result";

const camel = (s: string) => s.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

/** Maps an ActionResult to human messages (design system voice: what happened, what to do). */
export function useErrorMessages() {
  const t = useTranslations("errors");

  /** Banner text for a failed result; null when the result is ok. */
  const message = (result: ActionResult<unknown> | undefined): string | null => {
    if (!result || result.ok) return null;
    // A plan limit is not a bad field: say what to do (e.g. max_branches reached).
    const detail = result.detail as { errors?: { field: string; code: string }[] } | undefined;
    const limit = detail?.errors?.find((e) => e.code === "limit" && t.has(`limit.${e.field}`));
    return limit ? t(`limit.${limit.field}`) : t(result.code);
  };

  /** Per-field messages from VALIDATION_FAILED / DUPLICATE details, keyed by the camelCase form field. */
  const fieldErrors = (result: ActionResult<unknown> | undefined): Record<string, string> => {
    if (!result || result.ok) return {};
    const detail = result.detail as { errors?: { field: string; code: string }[]; field?: string } | undefined;
    const out: Record<string, string> = {};
    for (const e of detail?.errors ?? []) {
      out[camel(e.field)] = t.has(`field.${e.code}`) ? t(`field.${e.code}`) : t("field.invalid");
    }
    if (result.code === "DUPLICATE" && detail?.field) out[camel(detail.field)] = t("DUPLICATE");
    return out;
  };

  return { message, fieldErrors, network: t("network") };
}
