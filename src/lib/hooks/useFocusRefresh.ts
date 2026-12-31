"use client";

import { useEffect, useEffectEvent, useState } from "react";
import { CLOSED_EVENT } from "@/lib/actions/closed-watch";
import { ASK_WITHIN, onLeaving, sessionAsk } from "@/lib/actions/session-ask";
import { useSettledRefresh } from "./useSettledRefresh";

/** after this long the page says that its figures are being read (ms): on a good line nothing flickers */
const SLOW = 1_000;

/**
 * Reads the page again when the person comes back to it, while `when` says so: a colleague may have changed what it shows. What is typed on it stays. So the session is
 * asked for first: without one the read would leave for the sign-in page with everything typed. When it is over nothing is read, `closed` is told, and the dialog of a
 * pressed form says it (ClosedSession.tsx). However late a good answer comes, the page is read; a late «signed out» is not acted on, for the person may have signed in
 * since. And the question is cut when they leave the page (session-ask.ts): its answer takes a dead session's cookie away, and may not come while they sign in elsewhere.
 * Returned, for the page to say it: `reading` = still on the way after a second; `stale` = it could not be read, and what the page shows may be old. `shown` = the read
 * the page shows: with another one, whatever asked for it, nothing is stale any more.
 */
export function useFocusRefresh(when: () => boolean, closed: () => void, shown: unknown): "reading" | "stale" | null {
  const { refresh, settling } = useSettledRefresh();
  const [session] = useState(() => sessionAsk());
  const [now, setNow] = useState<"asking" | { stale: unknown } | null>(null);
  const [slow, setSlow] = useState(false);
  const back = useEffectEvent(async () => {
    if (!when()) return;
    setNow("asking");
    const since = Date.now(), state = await session.state();
    // a press may have gone out while the answer was awaited
    if (!when()) return setNow(null);
    if (state === "in") { setNow(null); return refresh(); }
    if (state === "unknown" || Date.now() - since > ASK_WITHIN) return setNow({ stale: shown });
    setNow(null);
    closed();
    window.dispatchEvent(new Event(CLOSED_EVENT));
  });
  useEffect(() => {
    const look = () => { void back(); };
    window.addEventListener("focus", look);
    const stop = onLeaving(session.drop);
    return () => { stop(); session.drop(); window.removeEventListener("focus", look); };
  }, [session]);
  const busy = now === "asking" || settling;
  useEffect(() => {
    if (!busy) return;
    const id = window.setTimeout(() => setSlow(true), SLOW);
    return () => { window.clearTimeout(id); setSlow(false); };
  }, [busy]);
  return busy ? (slow ? "reading" : null) : now && now.stale === shown ? "stale" : null;
}
