"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { reverseDeliveryAction } from "../../actions";
import { useIntentKey } from "../stock/doc-client";
import { deliveryErrorsOf } from "./delivery-errors";

/** «اعكس الإذن» (T012): the goods come back to the warehouse and to the customer's reservation. A reason is asked for; one request id for one intent. */
export function NoteReverse({ companyId, noteId, number, warehouse, active, open: opened = false }: { /** the note stands: it can be reversed. After its reversal the part stays on the page, with its message */ active: boolean; companyId: string; noteId: string; number: string; warehouse: string; /** design previews */ open?: boolean }) {
  const t = useTranslations("inventory.deliveries.note");
  const td = useTranslations("inventory.deliveries.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const intent = useIntentKey();
  const inFlight = useRef(false);
  const [open, setOpen] = useState(opened);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [done, setDone] = useState<"done" | "changed" | null>(null);
  const [error, setError, refusal] = useRefusalError();

  async function run() {
    if (inFlight.current) return;
    inFlight.current = true;
    setPending(true);
    setError(null);
    try {
      const res = await reverseDeliveryAction({ companyId, noteId, reason, requestId: intent.get() });
      if (res.ok) {
        intent.reset();
        setOpen(false);
        setDone((res.data as { alreadyDone?: boolean } | null)?.alreadyDone ? "changed" : "done");
        router.refresh();
      } else setError(deliveryErrorsOf(td, te, res).form ?? te("UNKNOWN"), res);
    } catch (e) {
      setError(te(isStaleActionError(e) ? "staleVersion" : "network"));
    } finally {
      inFlight.current = false;
      setPending(false);
    }
  }

  return (
    <Stack>
      {done ? <Alert tone={done === "done" ? "success" : "info"}>{t(done === "done" ? "reversedNow" : "changed")}</Alert> : null}
      {active && !done ? <Row><Button onClick={() => setOpen(true)}>{t("reverse")}</Button></Row> : null}
      <ConfirmDialog open={open} title={t("reverseTitle", { number })} onClose={() => { setOpen(false); setError(null); }} onConfirm={() => void run()} confirmLabel={t("reverse")} cancelLabel={t("back")}
        tone="danger" pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("reverseConfirm", { warehouse })}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
