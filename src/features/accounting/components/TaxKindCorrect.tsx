"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Field } from "@/components/ui/Field";
import { RadioGroup } from "@/components/ui/inputs";
import { Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { TaxRow } from "@/types/accounting";
import { correctTaxKindAction } from "../actions";
import { CORRECTABLE_TAX_KINDS, correctionErrors, correctionInput } from "./tax-kind-correct-model";
import type { CorrectableTaxKind } from "./tax-kind-correct-model";

/**
 * T007 Task 4 (T7-A2): the one correction of a legacy 0% tax's kind (tax_kind_correct). The dialog says what it does (the tax report
 * classifies every document of the tax, past and future, by the new kind; no amount changes) and that it is done once, then asks for the
 * kind and the reason; the confirm button stays off until both are given. Mount it with a key per tax: the choice starts empty.
 */
export function TaxKindCorrect({ companyId, tax, open, onClose, onDone }: {
  companyId: string; tax: TaxRow; open: boolean; onClose: () => void; onDone: () => void;
}) {
  const form = useActionForm(correctTaxKindAction);
  const [kind, setKind] = useState<CorrectableTaxKind | null>(null);
  const [reason, setReason] = useState("");

  async function onConfirm() {
    if (!kind) return;
    const res = await form.submit(correctionInput(companyId, tax.id, kind, reason));
    if (res?.ok) onDone();
  }

  return (
    <TaxKindCorrectView tax={tax} open={open} onClose={onClose} kind={kind} onKind={setKind} reason={reason} onReason={setReason}
      onConfirm={onConfirm} pending={form.pending} result={form.result ?? null} error={form.error} />
  );
}

/** The reason's length (tax_kind_correct's reason rule, 1..400 after trimming). */
export const REASON_MAX = 400;

/** The dialog itself, without state (what TaxKindCorrect shows; rendered on its own by the tests). */
export function TaxKindCorrectView({ tax, open, onClose, kind, onKind, reason, onReason, onConfirm, pending, result, error }: {
  tax: TaxRow; open: boolean; onClose: () => void; kind: CorrectableTaxKind | null; onKind: (k: CorrectableTaxKind) => void;
  reason: string; onReason: (v: string) => void; onConfirm: () => void; pending: boolean;
  result: ActionResult<unknown> | null; error: string | null;
}) {
  const t = useTranslations("accounting.taxes");
  const tc = useTranslations("accounting.taxes.correct");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const errs = correctionErrors(tc, te, result);
  // a field refusal is said on its field; any other (permission, read-only company, not found) on the error line with its fix
  const other = result && !result.ok && result.code !== "VALIDATION_FAILED";
  return (
    <ConfirmDialog open={open} onClose={onClose} onConfirm={onConfirm} tone="danger" pending={pending}
      title={tc("title", { name: tax.nameAr })} confirmLabel={tc("confirm")} cancelLabel={c("cancel")}
      confirmDisabled={kind === null || reason.trim() === ""}
      notices={other ? <ErrorAlert error={error} refusal={result} /> : null}>
      <Text>{tc("explain")}</Text>
      <Text variant="meta">{tc("once")}</Text>
      <RadioGroup legend={tc("kind")} name="correct-kind" value={kind ?? ""} onChange={(v) => onKind(v as CorrectableTaxKind)}
        options={CORRECTABLE_TAX_KINDS.map((k) => ({ value: k, label: t(`kinds.${k}`) }))} errors={errs.kind} />
      {/* fix round 1: the reason field is the dialog's own so it can carry maxLength (ConfirmDialog's reason prop has none) */}
      <Field as="textarea" label={tc("reason")} value={reason} onChange={(e) => onReason(e.target.value)} required rows={3}
        maxLength={REASON_MAX} hint={tc("reasonHint")} error={errs.reason.length ? errs.reason.join(" ") : undefined} />
    </ConfirmDialog>
  );
}
