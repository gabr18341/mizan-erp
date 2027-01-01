"use client";

// A request that was sent and not judged yet, and the page's word of it (T013 PR 3; PR 4a uses it for distributions). In the page's first load, never in a dialog's own chunk.
import { useTranslations } from "next-intl";
import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { holdUnanswered } from "@/lib/actions/closed-watch";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { tabStore } from "@/lib/inventory/pending-receipt";
import { judges } from "@/lib/inventory/receive-form";
import { dropClaim, keepClaim, readClaim } from "@/lib/purchases/pending-claim";
import type { ClaimPlace, PendingClaim } from "@/lib/purchases/pending-claim";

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
export function MaybeRecorded({ requests, open, shown, onForget, distribution = false, closed = "lostClosed" }: { /** another sentence for the last press, of the distributions */ closed?: "lostClosed" | "lostExpense" | "lostBill"; /** the sentences of a distribution, not of a claim */ distribution?: boolean; requests: ClaimRequests; open: boolean; /** its button is there */ shown: boolean; onForget: () => void }) {
  const tc = useTranslations("purchases.claims");
  const td = useTranslations("purchases.distributions");
  const t = distribution ? td : tc;
  if (open || !requests.lost) return null;
  if (requests.recorded !== null) return <Alert tone="info" action={<Button variant="ghost" onClick={onForget}>{t("understood")}</Button>}>{t("wasRecorded", { number: requests.recorded })}</Alert>;
  return shown ? <Alert tone="warning">{distribution ? td(closed) : tc("lostClosed")}</Alert> : null;
}
