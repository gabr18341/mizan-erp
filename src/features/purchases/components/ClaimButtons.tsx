"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Actions, Stack } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import type { ClaimableLine, ClaimImport, ClaimRow } from "@/types/claims";
import type { Currency } from "@/types/purchases";
import { MaybeRecorded, useClaimRequests } from "./KeptRequests";

export { useClaimRequests } from "./KeptRequests";
export type { ClaimRequests } from "./KeptRequests";

// The dialogs are fetched at the first press (bundle budget). What decides is not: the request's id, whether it may have been recorded, and the page's word of it are here, in
// the page's first load. Once opened a dialog stays on the page, closed or not: opened again it has what was typed and the SAME id, so pressing again never records twice.
const load = () => import("./ClaimDialogs");
const CloseRest = lazyRetry(() => load().then((m) => m.CloseRestDialog));
const Settle = lazyRetry(() => load().then((m) => m.SettleDialog));
const Undo = lazyRetry(() => load().then((m) => m.UndoDialog));

/** «أغلق الباقي» on a purchase received by notes: what will not come is claimed from the supplier (T013 PR 3). It is on the page though nothing is left, for a request that may have closed the rest. */
export function CloseRestButton({ companyId, userId, invoice, lines, known }: { companyId: string; /** who is signed in: whose requests are kept */ userId: string | null; invoice: { id: string; currency: Currency; /** of an import */ importOf?: ClaimImport }; lines: ClaimableLine[];
  /** the requests its claims were made by, each with the claim's number */ known: Record<string, string> }) {
  const t = useTranslations("purchases.claims");
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests(userId ? { companyId, invoiceId: invoice.id, claimId: null, what: "new", userId } : null, known);
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  return (
    <>
      {lines.length > 0 ? <Button icon="clipboard" pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t("closeRest")}</Button> : null}
      <MaybeRecorded requests={requests} open={open} shown={lines.length > 0} onForget={() => { requests.forget(); setAsked(false); }} />
      {asked ? <CloseRest companyId={companyId} invoice={invoice} lines={lines} requests={requests} open={open} onClose={() => setOpen(false)} onDone={refresh} /> : null}
    </>
  );
}

type Of = { companyId: string; userId: string | null; claim: ClaimRow; items?: Record<string, string> };
/** One thing that can be done to a claim: its button, its dialog and its requests. */
function ClaimAction({ companyId, userId, claim, items, what, shown }: Of & { what: "settle" | "answer" | "claim"; /** it can be done now */ shown: boolean }) {
  const t = useTranslations("purchases.claims");
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests(userId ? { companyId, invoiceId: claim.invoiceId, claimId: claim.id, what, userId } : null, Object.fromEntries(claim.requests.map((x) => [x, claim.number])));
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  const shared = { companyId, claim, items, requests, open, onClose: () => setOpen(false), onDone: refresh };
  return (
    <>
      {shown ? <Button icon={what === "settle" ? "check" : undefined} variant={what === "settle" ? undefined : "ghost"} pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t(what === "settle" ? "settle" : what === "answer" ? "undoSettlement" : "cancel")}</Button> : null}
      <MaybeRecorded requests={requests} open={open} shown={shown} onForget={() => { requests.forget(); setAsked(false); }} />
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
