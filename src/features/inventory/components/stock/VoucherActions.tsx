"use client";

import { useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ActionResult } from "@/lib/actions/result";
import type { VoucherDirection } from "@/types/voucher";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { cancelVoucherAction, postVoucherAction } from "../../actions";
import { isConflict, useIntentKey, useSayWarnings } from "./doc-client";
import { useClearOnDateSaved, useDraftDirty, useReportDateRefusal } from "./draft-scope-ctx";
import { useVoucherErrors } from "./voucher-client";
import { dialogRefusals } from "./voucher-model";

/**
 * Draft: carry out (post) or cancel. Posting is for a member with inventory.voucher.post (`canPost`, his EFFECTIVE permission: the owner may
 * switch it off for a role), cancelling for one who prepares (`canDraft`); the RPCs decide. One request id per intent, so a second tap or a
 * retry after a lost answer is the same post; a voucher that is no longer a draft is not an error: the page is read again.
 */
export function VoucherActions({ companyId, today, docDate, doc, lines, canDraft, canPost, costVisible, summary, preview }: {
  companyId: string;
  /** The company's day as the server computed it (a count refusal never suggests a later day). */
  today: string;
  /** The stored date of the draft: a save with another date drops the refusal still shown here. */
  docDate?: string | null; doc: { id: string; number: string; status: "draft" | "posted" | "cancelled"; direction: VoucherDirection };
  /** The voucher's lines in order: a refusal names the line and its item. */
  lines: { itemId: string; itemName: string; batchId: string }[];
  canDraft: boolean; canPost: boolean; costVisible: boolean;
  /** The lines as shown, in the confirmation. */
  summary: ReactNode;
  preview?: { error?: ActionResult<never>; replayed?: boolean; quiet?: boolean };
}) {
  const t = useTranslations("inventory.stock.vouchers");
  const tc = useTranslations("inventory.stock.common");
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const sayWarnings = useSayWarnings();
  const voucherErrors = useVoucherErrors({ costVisible, today });
  const reportDateRefusal = useReportDateRefusal();
  const postIntent = useIntentKey();
  const planCtx = { itemNames: Object.fromEntries(lines.map((l) => [l.itemId, l.itemName])), lines: lines.map((l) => ({ itemId: l.itemId, batchId: l.batchId })) };
  const refusals = (v: { fields: Record<string, string>; lines: Record<number, string> }) => dialogRefusals(v, (n) => t("lineN", { n }));
  const [dialog, setDialog] = useState<"post" | "cancel" | null>(preview?.error ? "post" : null);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  // a second tap before the re-render that disables the button must not send a second request
  const inFlight = useRef(false);
  const [error, setError, refusal] = useRefusalError(preview?.error ? voucherErrors(preview.error, planCtx).form : null);
  const [lineErrors, setLineErrors] = useErrorState<string[]>(
    preview?.error ? refusals(voucherErrors(preview.error, planCtx)) : [],
  );
  const dirty = useDraftDirty();
  // design previews: the refusal that opens the dialog marks the open editor's date field like a real post would
  useClearOnDateSaved(docDate, () => { setError(null); setLineErrors([]); });
  useEffect(() => {
    if (preview?.quiet) notify.warning(t("changedMeanwhile"), ofThisPage(doc.id, doc.number), { op: "changed" });
    if (preview?.replayed) { notify.success(t("posted"), { doc: ofThisPage(doc.id, doc.number) }); sayWarnings({ replayed: true, warnings: null }, [], ofThisPage(doc.id, doc.number), "post"); }
    if (preview?.error) reportDateRefusal(voucherErrors(preview.error, planCtx).fields.doc_date ?? null);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  async function run(kind: "post" | "cancel") {
    if (inFlight.current) return;
    inFlight.current = true;
    setPending(true); setError(null); setLineErrors([]);
    if (kind === "post") reportDateRefusal(null);
    try {
      const res = await (kind === "post"
        ? postVoucherAction({ companyId, voucherId: doc.id, requestId: postIntent.get() })
        : cancelVoucherAction({ companyId, voucherId: doc.id, reason })).catch(() => undefined);
      const plan = voucherErrors(res, planCtx);
      if (res && !res.ok) {
        if (isConflict(res)) postIntent.reset();
        // not a draft any more (posted or cancelled by someone else, or by this very request): close quietly and read the page again
        if (plan.quiet) { setDialog(null); notify.warning(t("changedMeanwhile"), ofThisPage(doc.id, doc.number), { op: "changed" }); refresh(); return; }
        // the reasons the posting was refused are shown with their lines named (the dialog shows the lines)
        // a refusal about the draft's date is also marked on the open editor's date field
        reportDateRefusal(plan.fields.doc_date ?? null);
        const specific = refusals(plan);
        // the generic «check the marked fields» banner is only for when nothing specific is listed under it
        setError(specific.length > 0 && plan.genericForm ? null : plan.form, res);
        setLineErrors(specific);
        return;
      }
      if (!res) { setError(plan.form); return; }
      const data = res.data as { alreadyDone?: boolean } | null;
      if (kind === "post") postIntent.reset();
      setDialog(null);
      if (data?.alreadyDone) notify.warning(t("changedMeanwhile"), ofThisPage(doc.id, doc.number), { op: "changed" });
      else { notify.success(kind === "post" ? t("posted") : t("cancelled"), { key: doc.id, doc: ofThisPage(doc.id, doc.number) }); sayWarnings(res.data, res.warnings, ofThisPage(doc.id, doc.number), kind); }
      refresh();
    } finally {
      inFlight.current = false;
      setPending(false);
    }
  }

  const draft = doc.status === "draft";
  const errorBox = <>
    <ErrorAlert error={error} refusal={refusal} />
    <ErrorAlert error={lineErrors.join("\n")} />
  </>;
  return (
    <Stack>
      {draft && (canPost || canDraft) ? (
        <Stack>
          {!canPost ? <Text variant="meta">{t("cannotPost")}</Text> : null}
          {dirty ? <Alert tone="warning">{tc("saveFirst")}</Alert> : null}
          <Row>
            {canPost ? <Button variant="primary" pending={settling} disabled={dirty} onClick={() => { setError(null); setLineErrors([]); setDialog("post"); }}>{t(`${doc.direction}.post`)}</Button> : null}
            {canDraft ? <Button variant="danger" disabled={settling} onClick={() => { setError(null); setLineErrors([]); setDialog("cancel"); }}>{t("cancel")}</Button> : null}
          </Row>
        </Stack>
      ) : null}
      {dialog === null ? errorBox : null}

      <ConfirmDialog open={dialog === "post"} title={t(`${doc.direction}.postTitle`)} onClose={() => setDialog(null)} onConfirm={() => void run("post")}
        confirmLabel={t(`${doc.direction}.post`)} cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={errorBox}>
        <Text>{t(`${doc.direction}.postConfirm`)}</Text>
        {summary}
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "cancel"} title={t("cancelTitle")} onClose={() => { setDialog(null); setReason(""); }} onConfirm={() => void run("cancel")}
        confirmLabel={t("cancel")} cancelLabel={tc("back")} tone="danger" pending={pending} notices={errorBox}
        reason={{ label: t("cancelReason"), value: reason, onChange: setReason }}>
        <Text>{t("cancelConfirm")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
