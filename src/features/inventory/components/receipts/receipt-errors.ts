// The receipt RPCs' refusals as their screens show them (pure): the deliveries' mapping, with the receipts' own sentences and shapes first.
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { isoToDisplay } from "@/lib/date/dates";
import { deliveryErrorsOf } from "../deliveries/delivery-errors";
import type { DeliveryErrorCtx } from "../deliveries/delivery-errors";
import { NO_ERRORS } from "../stock/doc-errors";
import type { DocErrors, FieldErr } from "../stock/doc-errors";
import { fmtNum } from "../stock/stock-format";

/** `tr` = inventory.receipts.errors, `te` = errors. The note's date is the documents' `doc_date`. */
export function receiptErrorsOf(tr: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown> | undefined | null, ctx: DeliveryErrorCtx = {}): DocErrors {
  if (!res || res.ok) return NO_ERRORS;
  const d = (res.detail ?? {}) as Record<string, unknown> & { errors?: FieldErr[] };
  const banner = (text: string): DocErrors => ({ ...NO_ERRORS, refusal: res, form: text });
  if (res.code === "IN_USE" && d.reason === "has_returns") return banner(tr("hasReturns"));
  if (res.code === "IN_USE" && d.reason === "consumed") {
    return banner(tr("consumed", { item: ctx.item?.(String(d.item_id)) ?? "", received: fmtNum(String(d.received ?? "0")), available: fmtNum(String(d.available ?? "0")) }));
  }
  // said once for the first line that lacks it: on that line
  if (res.code === "BATCH_REQUIRED" && typeof d.line === "number") return { ...NO_ERRORS, refusal: res, form: te("VALIDATION_FAILED"), lines: { [d.line]: tr("batchRequired") } };
  if (res.code === "DOCUMENT_NOT_DRAFT") return banner(tr("changed"));
  const errors = Array.isArray(d.errors) ? d.errors.map((e) => (e.code === "before_cost_change" ? { ...e, date: isoToDisplay(String(e.date ?? "")) }
    : e.code === "batch_expiry_mismatch" ? { ...e, existing: isoToDisplay(String(e.existing ?? "")) } : e)) : undefined;
  return deliveryErrorsOf(tr, te, errors ? { ...res, detail: { ...d, errors } } : res, ctx);
}
