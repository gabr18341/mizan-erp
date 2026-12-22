"use client";

import { useTranslations } from "next-intl";
import { useEffect, useMemo, useState } from "react";
import { BellButton } from "@/components/ui/Bell";
import type { ActionResult } from "@/lib/actions/result";
import { alertsCacheKey, readAlertsCache, settleAlerts } from "../alerts-cache";
import { alertItems } from "../alerts-model";
import type { AlertCounts, AlertItem } from "../alerts-model";

type Idle = Window & { requestIdleCallback?: (cb: () => void, o?: { timeout: number }) => number; cancelIdleCallback?: (id: number) => void };

/**
 * One GET of the counts (a route handler, not a Server Action: actions run one at a time per client, and a save must never wait behind the
 * bell). Any failure, an abort included, is a refusal: no count, never an error on the screen.
 */
async function readCounts(companyId: string, branchId: string | null, signal: AbortSignal): Promise<ActionResult<AlertCounts>> {
  const q = new URLSearchParams({ company: companyId, ...(branchId ? { branch: branchId } : {}) });
  try {
    const res = await fetch(`/api/alerts/counts?${q}`, { signal, credentials: "same-origin", cache: "no-store" });
    const body = (await res.json()) as ActionResult<AlertCounts>;
    return body && typeof body === "object" && "ok" in body ? body : { ok: false, code: "UNKNOWN" };
  } catch {
    return { ok: false, code: "UNKNOWN" };
  }
}

/**
 * The bell's counts for this company, user and branch: from the 10-minute memory, else read once the page is idle (after hydration; no
 * page waits for it). A failed or slow read shows no count rather than an error, and never counts kept for another user or branch.
 */
export function useAlertItems(input: {
  companyId: string;
  userId: string;
  branchId: string | null;
  rateStale: boolean;
  canRates: boolean;
  subscriptionDaysLeft: number | null;
  canSettings: boolean;
}): AlertItem[] {
  const { companyId, userId, branchId } = input;
  const key = alertsCacheKey(companyId, userId, branchId);
  // the counts are kept WITH the key they were read for: after a switch of branch or account, the old ones are not shown for a moment
  const [state, setState] = useState<{ key: string; counts: AlertCounts | null } | null>(null);
  useEffect(() => {
    let live = true;
    const abort = new AbortController();
    // after idle, the memory first (a hit costs no call), else one read; both land in a callback, never during the page's first render
    const read = () => {
      if (!live) return;
      const cached = readAlertsCache(key, Date.now());
      if (cached) {
        setState({ key, counts: cached });
        return;
      }
      void readCounts(companyId, branchId, abort.signal).then((res) => { if (live) setState({ key, counts: settleAlerts(key, res, Date.now()) }); });
    };
    const w = window as Idle;
    if (w.requestIdleCallback) {
      const id = w.requestIdleCallback(read, { timeout: 4000 });
      return () => { live = false; abort.abort(); w.cancelIdleCallback?.(id); };
    }
    const t = window.setTimeout(read, 1500);
    return () => { live = false; abort.abort(); window.clearTimeout(t); };
  }, [key, companyId, branchId]);
  const counts = state?.key === key ? state.counts : null;
  const { rateStale, canRates, subscriptionDaysLeft, canSettings } = input;
  return useMemo(
    () => alertItems({ companyId, branchId, counts, rateStale, canRates, subscriptionDaysLeft, canSettings }),
    [companyId, branchId, counts, rateStale, canRates, subscriptionDaysLeft, canSettings],
  );
}

/** The bell: the number of alerts on it (none: no count). It opens the panel; hovering or focusing it fetches the panel's code. */
export function AlertsBell({ items, onOpen, onWarm, side }: { items: AlertItem[]; onOpen: () => void; onWarm?: () => void; side?: boolean }) {
  const t = useTranslations("alerts");
  const n = items.length;
  return <BellButton label={n ? t("bellWithCount", { count: n }) : t("bell")} count={n} onClick={onOpen} onWarm={onWarm} place={side ? "side" : "bar"} />;
}
