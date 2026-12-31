"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Actions } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import type { ClaimableLine, ClaimRow } from "@/types/claims";
import type { Currency } from "@/types/purchases";

// The dialogs are fetched at the first press (bundle budget). Once opened they stay on the page, closed or not: a dialog closed after a lost answer opens again with
// what was typed and the SAME request id, so pressing again never records twice.
const load = () => import("./ClaimDialogs");
const CloseRest = lazyRetry(() => load().then((m) => m.CloseRestDialog));
const Settle = lazyRetry(() => load().then((m) => m.SettleDialog));
const Undo = lazyRetry(() => load().then((m) => m.UndoDialog));

/** «أغلق الباقي» on a purchase received by notes: what will not come is claimed from the supplier (T013 PR 3). */
export function CloseRestButton({ companyId, invoice, lines }: { companyId: string; invoice: { id: string; currency: Currency }; lines: ClaimableLine[] }) {
  const t = useTranslations("purchases.claims");
  const { refresh, settling } = useSettledRefresh();
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  return (
    <>
      <Button icon="clipboard" pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t("closeRest")}</Button>
      {asked ? <CloseRest companyId={companyId} invoice={invoice} lines={lines} open={open} onClose={() => setOpen(false)} onDone={refresh} /> : null}
    </>
  );
}

type Ask = "settle" | "answer" | "claim";
/** What can be done to a claim now: the supplier's answer, the cancel of the last answer, the cancel of the claim (once no answer stands). */
export function ClaimActions({ companyId, claim, items }: { companyId: string; claim: ClaimRow; /** the names of its items: a refusal says which */ items?: Record<string, string> }) {
  const t = useTranslations("purchases.claims");
  const { refresh, settling } = useSettledRefresh();
  const [open, setOpen] = useState<Ask | null>(null);
  const [asked, setAsked] = useState<Ask[]>([]);
  const ask = (a: Ask) => { setAsked((all) => (all.includes(a) ? all : [...all, a])); setOpen(a); };
  const shared = { companyId, claim, items, onClose: () => setOpen(null), onDone: refresh };
  const last = claim.lastSettlement;
  return (
    <>
      <Actions>
        {claim.status === "open" ? <Button icon="check" pending={settling} onClick={() => ask("settle")}>{t("settle")}</Button> : null}
        {claim.status !== "cancelled" && last ? <Button variant="ghost" pending={settling} onClick={() => ask("answer")}>{t("undoSettlement")}</Button> : null}
        {claim.status === "open" && !last ? <Button variant="ghost" pending={settling} onClick={() => ask("claim")}>{t("cancel")}</Button> : null}
      </Actions>
      {asked.includes("settle") ? <Settle {...shared} open={open === "settle"} /> : null}
      {asked.includes("answer") ? <Undo key={last?.id} {...shared} what="answer" open={open === "answer"} /> : null}
      {asked.includes("claim") ? <Undo {...shared} what="claim" open={open === "claim"} /> : null}
    </>
  );
}
