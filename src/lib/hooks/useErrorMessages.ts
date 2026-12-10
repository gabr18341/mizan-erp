"use client";

import { useTranslations } from "next-intl";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { noteResult } from "@/lib/nav/fix-note";

const camel = (s: string) => s.replace(/_([a-z])/g, (_, c: string) => c.toUpperCase());

type FieldError = { field: string; code: string; line?: number; row?: number };
type Detail = { errors?: FieldError[]; field?: string } | undefined;

/** Maps an ActionResult to human messages (design system voice: what happened, what to do). */
export function useErrorMessages() {
  const t = useTranslations("errors");

  /** Banner text for a failed result; null when the result is ok (see errorMessage). */
  // a refusal whose fix lies on another page (nav round N3): ErrorAlert shows its action from what is noted under the sentence
  const message = (result: ActionResult<unknown> | undefined): string | null => {
    const text = errorMessage(t, result);
    noteResult(text, result);
    return text;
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
      const text = fieldMessage(t, e.field, e.code);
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
