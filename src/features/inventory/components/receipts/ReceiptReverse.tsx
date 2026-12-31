"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { reverseReceiptAction } from "../../actions";
import { useIntentKey } from "../stock/doc-client";
import { receiptErrorsOf } from "./receipt-errors";

/** «ألغِ الإذن» (T013): the goods leave the warehouse and go back to what is awaited from the supplier. Refused when some of them left it already. One request id for one intent. */
export function ReceiptReverse({ companyId, noteId, number, warehouse, items, active, open: opened = false }: { /** the note stands: it can be reversed. After its reversal the part stays on the page, with its message */ active: boolean; companyId: string; noteId: string; number: string; warehouse: string; /** the names of its items: a refusal says which */ items: Record<string, string>; /** design previews */ open?: boolean }) {
  const t = useTranslations("inventory.receipts.note");
  const td = useTranslations("inventory.receipts.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const intent = useIntentKey();
  const inFlight = useRef(false);
  const [open, setOpen] = useState(opened);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError();

  async function run() {
    if (inFlight.current) return;
    inFlight.current = true;
    setPending(true);
    setError(null);
    try {
      const res = await reverseReceiptAction({ companyId, noteId, reason, requestId: intent.get() });
      if (res.ok) {
        intent.reset();
        setOpen(false);
        if ((res.data as { alreadyDone?: boolean } | null)?.alreadyDone) notify.warning(t("changed"), ofThisPage(noteId, number), { op: "reverse" });
        else notify.success(t("reversedNow"), { doc: ofThisPage(noteId, number) });
        refresh();
      } else setError(receiptErrorsOf(td, te, res, { item: (id) => items[id] }).form ?? te("UNKNOWN"), res);
    } catch (e) {
      setError(te(isStaleActionError(e) ? "staleVersion" : "network"));
    } finally {
      inFlight.current = false;
      setPending(false);
    }
  }

  return (
    <Stack>
      {active ? <Row><Button pending={settling} onClick={() => setOpen(true)}>{t("reverse")}</Button></Row> : null}
      <ConfirmDialog open={open} title={t("reverseTitle", { number })} onClose={() => { setOpen(false); setError(null); }} onConfirm={() => void run()} confirmLabel={t("reverse")} cancelLabel={t("back")}
        tone="danger" pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("reverseConfirm", { warehouse })}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
