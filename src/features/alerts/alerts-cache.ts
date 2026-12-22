// The bell's memory (T7-D, Review Focus 5): sessionStorage, 10 minutes, one entry per company, user and branch, so a second account on
// the same device or another branch never shows these counts. A failed read writes nothing and shows nothing (never older counts).
import type { ActionResult } from "@/lib/actions/result";
import type { AlertCounts } from "./alerts-model";

export const ALERTS_TTL_MS = 600_000;

export function alertsCacheKey(companyId: string, userId: string, branchId: string | null): string {
  return `mz:alerts:${companyId}:${userId}:${branchId ?? "-"}`;
}

const sessionStore = (): Storage | null => {
  try {
    return typeof window === "undefined" ? null : window.sessionStorage;
  } catch {
    return null;
  }
};

/** The counts kept under `key` if they were written less than 10 minutes before `now`; otherwise null. */
export function readAlertsCache(key: string, now: number, storage: Storage | null = sessionStore()): AlertCounts | null {
  try {
    const raw = storage?.getItem(key);
    if (!raw) return null;
    const v = JSON.parse(raw) as { at?: unknown; counts?: { asOf?: unknown } };
    if (typeof v.at !== "number" || now < v.at || now - v.at >= ALERTS_TTL_MS) return null;
    if (!v.counts || typeof v.counts.asOf !== "string") return null;
    return v.counts as AlertCounts;
  } catch {
    return null;
  }
}

export function writeAlertsCache(key: string, value: AlertCounts, now: number, storage: Storage | null = sessionStore()): void {
  try {
    storage?.setItem(key, JSON.stringify({ at: now, counts: value }));
  } catch {
    // a full or refused storage only costs a read next time
  }
}

/** What the bell shows after a read: the counts (kept for 10 minutes) or, when the read failed, nothing (and nothing is kept). */
export function settleAlerts(key: string, result: ActionResult<AlertCounts>, now: number, storage: Storage | null = sessionStore()): AlertCounts | null {
  if (!result.ok) {
    try { storage?.removeItem(key); } catch { /* nothing kept either way */ }
    return null;
  }
  writeAlertsCache(key, result.data, now, storage);
  return result.data;
}
