"use client";

// Client helper of the voucher screens: a failed result -> the banner, field and per-line sentences (voucherErrorPlan decides where).
import { useTranslations } from "next-intl";
import type { ActionResult } from "@/lib/actions/result";
import { isoToDisplay } from "@/lib/date/dates";
import { NO_ERRORS } from "./doc-client";
import type { DocErrors } from "./doc-client";
import { planMessages, voucherErrorPlan } from "./voucher-model";
import type { PlanCtx } from "./voucher-model";

export type VoucherErrors = DocErrors & { quiet?: "notDraft"; genericForm?: boolean };

export function useVoucherErrors(base: { costVisible: boolean; today?: string }) {
  const te = useTranslations("errors");
  return (res: ActionResult<unknown> | undefined, ctx: { itemNames: Record<string, string>; lines: PlanCtx["lines"] }): VoucherErrors => {
    if (res?.ok) return NO_ERRORS;
    const plan = voucherErrorPlan(res, { ...base, ...ctx, day: isoToDisplay });
    return planMessages(plan, (m) => te(m.key, m.values));
  };
}
