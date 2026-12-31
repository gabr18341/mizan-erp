"use client";

import { useTranslations } from "next-intl";
import { useEffect, useRef, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Actions, Stack } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { holdUnanswered } from "@/lib/actions/closed-watch";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { judges } from "@/lib/inventory/receive-form";
import type { ClaimableLine, ClaimRow } from "@/types/claims";
import type { Currency } from "@/types/purchases";

// The dialogs are fetched at the first press (bundle budget). What decides is not: the request's id, whether it may have been recorded, and the page's word of it are here, in
// the page's first load. Once opened a dialog stays on the page, closed or not: opened again it has what was typed and the SAME id, so pressing again never records twice.
const load = () => import("./ClaimDialogs");
const CloseRest = lazyRetry(() => load().then((m) => m.CloseRestDialog));
const Settle = lazyRetry(() => load().then((m) => m.SettleDialog));
const Undo = lazyRetry(() => load().then((m) => m.UndoDialog));

/**
 * The requests of one dialog. `lost`: the last press may have been recorded, and nothing has said so or denied it since: no answer came, or the server had none from the
 * database (UNKNOWN). An answer given before the server looks for the request (the session is over, a right was withdrawn) does not end that (receive-form.ts, `judges`).
 */
export function useClaimRequests() {
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [pending, setPending] = useState(false);
  const [lost, setLost] = useState(false);
  // while it may have been recorded, the dialog of a closed session does not say that nothing was
  useEffect(() => (lost ? holdUnanswered() : undefined), [lost]);
  /** null: a press is on its way already. `res` undefined: no answer. `said`: the answer names what an earlier press recorded (`earlier`) */
  async function send<T>(call: (requestId: string) => Promise<ActionResult<T>>): Promise<{ res?: ActionResult<T>; stale: boolean; said: boolean } | null> {
    if (busy.current) return null;
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await call(ids.get()).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(false);
    if (!res ? !stale : !res.ok && res.code === "UNKNOWN") setLost(true);
    else if (res && judges(res)) setLost(false);
    if (res?.ok) ids.reset();
    return { res, stale, said: ids.refused(res) };
  }
  return { send, pending, lost, earlier: ids.earlier };
}
export type ClaimRequests = ReturnType<typeof useClaimRequests>;

/** On the page while the dialog is closed: the last press may have been recorded, and what to do. */
function MaybeRecorded({ requests, open }: { requests: ClaimRequests; open: boolean }) {
  const t = useTranslations("purchases.claims");
  return requests.lost && !open ? <Alert tone="warning">{t("lostClosed")}</Alert> : null;
}

/** «أغلق الباقي» on a purchase received by notes: what will not come is claimed from the supplier (T013 PR 3). */
export function CloseRestButton({ companyId, invoice, lines }: { companyId: string; invoice: { id: string; currency: Currency }; lines: ClaimableLine[] }) {
  const t = useTranslations("purchases.claims");
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests();
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  return (
    <>
      <Button icon="clipboard" pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t("closeRest")}</Button>
      <MaybeRecorded requests={requests} open={open} />
      {asked ? <CloseRest companyId={companyId} invoice={invoice} lines={lines} requests={requests} open={open} onClose={() => setOpen(false)} onDone={refresh} /> : null}
    </>
  );
}

type Of = { companyId: string; claim: ClaimRow; items?: Record<string, string> };
/** One thing that can be done to a claim: its button, its dialog and its requests. */
function ClaimAction({ companyId, claim, items, what, shown }: Of & { what: "settle" | "answer" | "claim"; /** it can be done now */ shown: boolean }) {
  const t = useTranslations("purchases.claims");
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests();
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  const shared = { companyId, claim, items, requests, open, onClose: () => setOpen(false), onDone: refresh };
  return (
    <>
      {shown ? <Button icon={what === "settle" ? "check" : undefined} variant={what === "settle" ? undefined : "ghost"} pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t(what === "settle" ? "settle" : what === "answer" ? "undoSettlement" : "cancel")}</Button> : null}
      {shown ? <MaybeRecorded requests={requests} open={open} /> : null}
      {!asked ? null : what === "settle" ? <Settle {...shared} /> : <Undo {...shared} what={what} />}
    </>
  );
}
/** What can be done to a claim now: the supplier's answer, the cancel of the last answer, the cancel of the claim (once no answer stands). `items`: their names, for a refusal that says which. */
export function ClaimActions(p: Of) {
  const { status, lastSettlement: last } = p.claim;
  return (
    <Stack>
      <Actions>
        <ClaimAction {...p} what="settle" shown={status === "open"} />
        <ClaimAction key={last?.id ?? "none"} {...p} what="answer" shown={status !== "cancelled" && !!last} />
        <ClaimAction {...p} what="claim" shown={status === "open" && !last} />
      </Actions>
    </Stack>
  );
}
