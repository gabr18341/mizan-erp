// The one correction of a legacy 0% tax's kind (T007 Task 4, T7-A2), pure. tax_kind_correct (migration 20270122000003) is the authority:
// it refuses whatever this lets through. These rules decide when the screen offers the correction and what the refusals say.
import type { ActionResult } from "@/lib/actions/result";
import { fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { CORRECTABLE_TAX_KINDS } from "@/types/accounting";
import type { CorrectableTaxKind, TaxRow } from "@/types/accounting";

export { CORRECTABLE_TAX_KINDS };
export type { CorrectableTaxKind };

/** A standard tax at 0% never corrected (the RPC's not_standard / rate_not_zero / already_corrected, seen before asking). */
export function canCorrectTaxKind(tax: Pick<TaxRow, "kind" | "rate" | "kindCorrectedAt">): boolean {
  return tax.kind === "standard" && Number(tax.rate) === 0 && tax.kindCorrectedAt === null;
}

/** What the dialog sends: the reason as typed (the schema and the RPC trim it). */
export function correctionInput(companyId: string, taxId: string, kind: CorrectableTaxKind, reason: string) {
  return { companyId, taxId, kind, reason };
}

/**
 * The sentences of a VALIDATION_FAILED answer, every error of it, by field: the dialog's own sentence (accounting.taxes.correct.errors.
 * <field>.<code>; the general editor's kind/rate_not_zero says something else), else the field's own «invalid» sentence (fix round 1:
 * the action's zod codes, e.g. reason too_big / too_small or kind invalid_value, say what the RPC's reason/invalid says), else the
 * general one. Any other answer: none (the dialog's error line and its fix link say it).
 */
export function correctionErrors(t: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown> | null | undefined) {
  const out: { kind: string[]; reason: string[] } = { kind: [], reason: [] };
  if (!result || result.ok || result.code !== "VALIDATION_FAILED") return out;
  const errors = (result.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors ?? [];
  for (const e of errors) {
    const key = `errors.${e.field}.${e.code}`;
    const own = `errors.${e.field}.invalid`;
    const text = t.has(key) ? t(key) : t.has(own) ? t(own) : fieldMessage(te, e.field, e.code);
    (e.field === "reason" ? out.reason : out.kind).push(text);
  }
  return out;
}
