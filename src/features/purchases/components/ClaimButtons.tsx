"use client";

import { useTranslations } from "next-intl";
import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { Alert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Actions, Stack } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { holdUnanswered } from "@/lib/actions/closed-watch";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { tabStore } from "@/lib/inventory/pending-receipt";
import { judges } from "@/lib/inventory/receive-form";
import { dropClaim, keepClaim, readClaim } from "@/lib/purchases/pending-claim";
import type { ClaimPlace, PendingClaim } from "@/lib/purchases/pending-claim";
import type { ClaimableLine, ClaimRow } from "@/types/claims";
import type { Currency } from "@/types/purchases";

// The dialogs are fetched at the first press (bundle budget). What decides is not: the request's id, whether it may have been recorded, and the page's word of it are here, in
// the page's first load. Once opened a dialog stays on the page, closed or not: opened again it has what was typed and the SAME id, so pressing again never records twice.
const load = () => import("./ClaimDialogs");
const CloseRest = lazyRetry(() => load().then((m) => m.CloseRestDialog));
const Settle = lazyRetry(() => load().then((m) => m.SettleDialog));
const Undo = lazyRetry(() => load().then((m) => m.UndoDialog));

const never = () => () => {};
/**
 * The requests of one dialog. `kept`: the last one may have been recorded, and nothing has said so or denied it since: no answer came, or the server had none from the
 * database (UNKNOWN). It is kept in the tab before it goes, so a page reloaded or left comes back to it, and until it is judged only the SAME request goes again, as it was. An
 * answer given before the server looks for the request (the session is over, a right was withdrawn) does not end that (receive-form.ts, `judges`).
 * `known`: the requests the page's own records were made or cancelled by, each with the claim's number: one of them needs no answer any more.
 */
export function useClaimRequests(at: ClaimPlace | null, known: Record<string, string> = {}) {
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [pending, setPending] = useState(false);
  const [kept, setKept] = useState<PendingClaim | null>(null);
  // the tab is looked in once, after the first draw, which is the server's
  const inBrowser = useSyncExternalStore(never, () => true, () => false);
  const [looked, setLooked] = useState(false);
  if (inBrowser && at && !looked) {
    setLooked(true);
    const was = readClaim(tabStore(), at);
    if (was) setKept(was);
  }
  const recorded = kept ? known[kept.body.requestId] ?? null : null;
  // while it may have been recorded, the dialog of a closed session does not say that nothing was
  const unsure = kept !== null && recorded === null;
  useEffect(() => (unsure ? holdUnanswered() : undefined), [unsure]);
  function forget() {
    if (at) dropClaim(tabStore(), at);
    setKept(null);
  }
  /** null: a press is on its way already. `res` undefined: no answer. `said`: the answer names what an earlier press recorded (`earlier`) */
  async function send<B extends PendingClaim["body"], T>(make: (requestId: string) => B, view: object, call: (body: B) => Promise<ActionResult<T>>): Promise<{ res?: ActionResult<T>; stale: boolean; said: boolean } | null> {
    if (busy.current) return null;
    busy.current = true;
    setPending(true);
    const id = ids.get();
    const going: PendingClaim = kept ?? { body: make(id), view };
    // before it goes: the page may not be there when the answer comes
    if (at) keepClaim(tabStore(), at, going);
    let stale = false;
    const res = await call(going.body as B).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(false);
    if (!res ? !stale : !res.ok && res.code === "UNKNOWN") setKept(going);
    else if (!kept || (res && judges(res))) forget(); // judged; or a first press that never reached a judge
    if (res?.ok) ids.reset();
    return { res, stale, said: ids.refused(res) };
  }
  return { send, pending, kept, lost: kept !== null, recorded, forget, earlier: ids.earlier };
}
export type ClaimRequests = ReturnType<typeof useClaimRequests>;

/** On the page while the dialog is closed: the last press may have been recorded and what to do, or it was, as the page itself shows. */
function MaybeRecorded({ requests, open, shown, onForget }: { requests: ClaimRequests; open: boolean; /** its button is there */ shown: boolean; onForget: () => void }) {
  const t = useTranslations("purchases.claims");
  if (open || !requests.lost) return null;
  if (requests.recorded !== null) return <PageState tone="success" action={<Button variant="ghost" onClick={onForget}>{t("understood")}</Button>}>{t("wasRecorded", { number: requests.recorded })}</PageState>;
  return shown ? <Alert tone="warning">{t("lostClosed")}</Alert> : null;
}

/** «أغلق الباقي» on a purchase received by notes: what will not come is claimed from the supplier (T013 PR 3). It is on the page though nothing is left, for a request that may have closed the rest. */
export function CloseRestButton({ companyId, userId, invoice, lines, known }: { companyId: string; /** who is signed in: whose requests are kept */ userId: string | null; invoice: { id: string; currency: Currency }; lines: ClaimableLine[];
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
