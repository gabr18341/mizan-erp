"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Text } from "@/components/ui/text";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Actions, Stack } from "@/components/ui/layout";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import type { ActionResult } from "@/lib/actions/result";
import type { PriceSuggestion } from "@/types/purchases";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { cancelPurchaseAction, postPurchaseAction } from "../actions";
import { purchaseErrorsOf, purchaseWarning, recordFix } from "./purchase-errors";
import { PriceSuggestions } from "./PriceSuggestions";

/**
 * A purchase invoice's buttons: a draft is posted (one request id per press: two presses, one post) or cancelled; a posted invoice is
 * cancelled with a reason (refused when its goods were sold, it was paid or returned: the message says which and where). The price
 * suggestions of a post made here are shown under it.
 */
export function InvoiceDocActions({ companyId, invoiceId, number, status, later = false, distributed = [], supplierId, canPost, canCancel, canPrices, canItems, names, usdRate }: {
  companyId: string; invoiceId: string; /** null: a draft has none */ number: string | null; status: "draft" | "posted" | "cancelled"; /** T013: its goods come in by receipt notes, not with it */ later?: boolean; /** T013: the distributions that stand on it: they are cancelled first */ distributed?: string[]; supplierId: string; canPost: boolean; canCancel: boolean;
  canPrices: boolean; canItems: boolean; names: [string, string][]; usdRate: string | null;
}) {
  const t = useTranslations("purchases.invoice");
  const tr = useTranslations("purchases.receipt");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [pending, setPending] = useState<"post" | "cancel" | null>(null);
  const [error, setError] = useErrorState<{ text: string; refusal: ActionResult<unknown> | null } | null>(null);
  const [confirm, setConfirm] = useState(false);
  const [reason, setReason] = useState("");
  const [suggestions, setSuggestions] = useState<PriceSuggestion[]>([]);
  const cash = useNegativeCash();

  function failed(res: ActionResult<unknown> | undefined, stale: boolean) {
    setError(res ? { text: purchaseErrorsOf(tp, te, res).form ?? te("UNKNOWN"), refusal: res } : { text: te(stale ? "staleVersion" : "network"), refusal: null });
  }
  async function post() {
    if (busy.current) return;
    busy.current = true;
    setPending("post");
    setError(null);
    let stale = false;
    const res = await cash.ask(postPurchaseAction)({ companyId, invoiceId, requestId: ids.get() }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(null);
    if (res?.ok) {
      ids.reset();
      const d = res.data as { price_suggestions?: PriceSuggestion[] } | null;
      setSuggestions(Array.isArray(d?.price_suggestions) ? d.price_suggestions : []);
      const posted = res.data as { number?: string; replayed?: boolean; receipt_mode?: string } | null;
      const doc = ofThisPage(invoiceId, String(posted?.number ?? t("draftTitle")));
      notify.success((posted?.replayed !== true && posted?.receipt_mode === "later" ? tr : t)(posted?.replayed === true ? "postedAgain" : "posted", { number: String(posted?.number ?? "") }), { doc });
      notify.warnings(res.warnings.map((w) => purchaseWarning(tp, w)), doc, { op: "post" });
      refresh();
      return;
    }
    failed(res, stale);
  }
  async function cancel() {
    if (busy.current) return;
    busy.current = true;
    setPending("cancel");
    setError(null);
    let stale = false;
    const res = await cancelPurchaseAction({ companyId, invoiceId, reason: reason.trim() }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(null);
    setConfirm(false);
    if (res?.ok) { notify.success(t(status === "draft" ? "draftCancelled" : "cancelled"), { doc: ofThisPage(invoiceId, number ?? t("draftTitle")) }); refresh(); return; }
    failed(res, stale);
  }

  const fix = recordFix(error?.refusal, { supplierId });
  return (
    <Stack>
      {cash.dialog}
      <ErrorAlert error={error?.text} action={<FixLink fix={fix} refusal={fix ? null : error?.refusal} />} testId="purchase-error" />
      {canPrices && suggestions.length > 0 ? <PriceSuggestions companyId={companyId} suggestions={suggestions} canEdit={canItems} names={new Map(names)} usdRate={usdRate} /> : null}
      <Actions>
        {status === "draft" && canPost ? <Button variant="primary" pending={pending === "post" || settling} pendingLabel={t("posting")} onClick={() => void post()}>{t("post")}</Button> : null}
        {status !== "cancelled" && canCancel ? <Button variant="danger" disabled={pending !== null || settling} onClick={() => (distributed.length > 0 ? setError({ text: tp("lines.stale_has_expenses", { numbers: distributed.join(", ") }), refusal: null }) : setConfirm(true))}>{status === "draft" ? t("cancelDraft") : t("cancel")}</Button> : null}
      </Actions>
      <ConfirmDialog open={confirm} tone="danger" title={status === "draft" ? t("cancelDraftTitle") : t("cancelTitle")} description={status === "draft" ? undefined : (later ? tr : t)("cancelWarning")}
        onClose={() => setConfirm(false)} onConfirm={() => void cancel()} confirmLabel={t("cancelConfirm")} cancelLabel={c("cancel")} pending={pending === "cancel"}
        reason={status === "posted" ? { label: t("cancelReason"), value: reason, onChange: setReason, required: true } : undefined}>
        <Text>{status === "draft" ? t("cancelDraftDetail") : (later ? tr : t)("cancelDetail")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
