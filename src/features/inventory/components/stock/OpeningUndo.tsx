"use client";

import { useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { undoOpeningAction } from "../../actions";
import { useDocErrors } from "./doc-client";

/**
 * Undo of an opening stock document (opening_stock_undo): owner only, with a reason. The moves go out on the document's own date and
 * its entry is reversed on that date; refused in a closed fiscal year or when an item moved after it (not_reversible with its reason).
 */
export function OpeningUndo({ companyId, openingId, entryDate, preview }: { companyId: string; openingId: string; entryDate: string; preview?: { open?: boolean; error?: string } }) {
  const t = useTranslations("inventory.stock.opening");
  const tc = useTranslations("inventory.stock.common");
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const docErrors = useDocErrors();
  const [open, setOpen] = useState(preview?.open ?? false);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError(preview?.error ?? null);

  async function undo() {
    setPending(true); setError(null);
    try {
      const res = await undoOpeningAction({ companyId, openingId, reason }).catch(() => undefined);
      if (!res) { setError(docErrors(undefined, true).form); return; }
      if (!res.ok) {
        const errs = (res.detail as { errors?: { field: string; code: string; reason?: string }[] } | undefined)?.errors ?? [];
        const nr = errs.find((e) => e.code === "not_reversible");
        if (errs.some((e) => e.code === "year_closed")) setError(t("yearClosed"));
        else if (nr) setError(t(`notReversible.${nr.reason && ["later_move", "cost_difference", "negative_before"].includes(nr.reason) ? nr.reason : "other"}`));
        else setError(docErrors(res).form, res);
        return;
      }
      setOpen(false); notify.success(t("undone"), { key: openingId }); refresh();
    } finally {
      setPending(false);
    }
  }

  return (
    <Stack>
      <Row><Button variant="danger" pending={settling} onClick={() => { setError(null); setOpen(true); }}>{t("undo")}</Button></Row>
      <ConfirmDialog open={open} title={t("undoTitle")} onClose={() => { setOpen(false); setReason(""); }} onConfirm={() => void undo()} confirmLabel={t("undo")}
        cancelLabel={tc("back")} tone="danger" pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}
        reason={{ label: t("undoReason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("undoConfirm", { date: entryDate })}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
