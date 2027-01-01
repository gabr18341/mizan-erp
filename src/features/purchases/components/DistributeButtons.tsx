"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { SrOnly } from "@/components/ui/text";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import type { DistributionRow } from "@/types/distributions";
import type { ImportOf } from "@/types/purchases";
import { MaybeRecorded, useClaimRequests } from "./KeptRequests";

// The window is fetched at the first press (bundle budget). The request's id, whether it may have been recorded and the page's word of it are here, in the page's first load.
const load = () => import("./DistributeDialog");
const Distribute = lazyRetry(() => load().then((m) => m.DistributeDialog));
const Undo = lazyRetry(() => load().then((m) => m.CancelDistributionDialog));
const Import = lazyRetry(() => import("./ImportDialog").then((m) => m.ImportDialog));

export type DistributionPlace = { companyId: string; /** who is signed in: whose requests are kept */ userId: string | null; invoiceId: string; /** the receipt note it is opened from */ noteId?: string;
  /** the requests the shipment's distributions were made and cancelled by, each with its number */ known: Record<string, string>;
  /** T013 PR 4b: the purchase's branch, where a supplier's bill is recorded; may pay an expense from a box, may type a rate */ branchId: string; may: { pay: boolean; rate: boolean } };

/** «وزّع مصروفًا»; with `row`, «عدّل» or «ألغِ التوزيع» of it. On the page though nothing can be done now (`shown`), for a request that may have been recorded. */
export function DistributeButton({ at, row, what = row ? "expenseEdit" : "expense", shown }: { at: DistributionPlace; row?: DistributionRow; what?: "expense" | "expenseEdit" | "expenseCancel"; shown: boolean }) {
  const t = useTranslations("purchases.distributions");
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests(at.userId ? { companyId: at.companyId, invoiceId: at.invoiceId, claimId: row?.id ?? null, what, userId: at.userId } : null, at.known);
  // an expense recorded from inside the window has its own request: it may have been recorded when the distribution was not
  const fresh = useClaimRequests(at.userId && what !== "expenseCancel" ? { companyId: at.companyId, invoiceId: at.invoiceId, claimId: row?.id ?? null, what: "expenseNew", userId: at.userId } : null);
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  /** how many windows were settled: the next one starts afresh */
  const [round, setRound] = useState(0);
  const shared = { at, row, requests, open, onClose: () => setOpen(false), onAfresh: () => { setRound(round + 1); setAsked(false); }, onDone: refresh };
  return (
    <>
      {shown ? <Button icon={what === "expense" ? "wallet" : undefined} variant={what === "expense" ? undefined : "ghost"} pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t(what)}{row ? <SrOnly> {row.number}</SrOnly> : null}</Button> : null}
      <MaybeRecorded distribution requests={requests} open={open} shown={shown} onForget={() => { requests.forget(); setAsked(false); }} />
      <MaybeRecorded distribution closed="lostExpense" requests={fresh} open={open} shown={shown} onForget={fresh.forget} />
      {!asked ? null : what === "expenseCancel" ? <Undo key={round} {...shared} row={row!} /> : <Distribute key={round} {...shared} fresh={fresh} />}
    </>
  );
}

/** «عدّل بيانات الاستيراد» */
export function ImportButton({ companyId, invoiceId, now }: { companyId: string; invoiceId: string; now: ImportOf }) {
  const t = useTranslations("purchases.import4a");
  const { refresh, settling } = useSettledRefresh();
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  return (
    <>
      <Button icon="settings" pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t("edit")}</Button>
      {asked ? <Import companyId={companyId} invoiceId={invoiceId} now={now} open={open} onClose={() => setOpen(false)} onAfresh={() => { setAsked(false); setOpen(false); }} onDone={refresh} /> : null}
    </>
  );
}
