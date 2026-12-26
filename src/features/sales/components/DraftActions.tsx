"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Actions } from "@/components/ui/layout";
import { cancelSaleDraftAction } from "../actions";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ErrorAlert } from "@/components/ui/Alert";
import { useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

/** A listed draft (review I-2): continue it in the sale form, or cancel it (sales.invoice.cancel; a draft needs no reason). */
export function DraftActions({ companyId, branch, id, canContinue, canCancel }: { branch: string | null; companyId: string; id: string; canContinue: boolean; canCancel: boolean }) {
  const t = useTranslations("sales.invoices");
  const te = useTranslations("errors");
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  async function cancel() {
    setPending(true);
    setError(null);
    const res = await cancelSaleDraftAction({ companyId, invoiceId: id }).catch(() => undefined);
    setPending(false);
    if (res?.ok) { notify.success(t("draftCancelled")); return refresh(); }
    // a draft posted meanwhile is refused for its missing reason: say it was posted, not «invalid»
    if (res && (res.code === "DOCUMENT_NOT_DRAFT" || res.code === "VALIDATION_FAILED")) { setError(t("draftGone")); return refresh(); }
    setError(res ? (te.has(res.code) ? te(res.code) : te("UNKNOWN")) : te("network"));
  }
  return (
    <Actions>
      {canContinue ? <Button variant="ghost" href={hrefWithBranch(`/${companyId}/sales/new?draft=${id}`, branch)}>{t("continueDraft")}</Button> : null}
      {canCancel ? <Button variant="ghost" type="button" pending={pending || settling} onClick={() => void cancel()}>{t("cancelDraft")}</Button> : null}
      <ErrorAlert error={error} />
    </Actions>
  );
}
