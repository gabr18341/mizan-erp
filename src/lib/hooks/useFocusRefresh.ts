"use client";

import { useEffect, useEffectEvent } from "react";
import { CLOSED_EVENT } from "@/lib/actions/closed-watch";
import { useSettledRefresh } from "./useSettledRefresh";

/**
 * Reads the page again when the person comes back to it, while `when` says so: a colleague may have changed what it shows. What is typed on it stays. So the session is
 * asked for first: without one the read would leave for the sign-in page with everything typed. Then nothing is read, `closed` is told, and the dialog of a pressed form
 * says it (ClosedSession.tsx). No answer at all: nothing is read, and nothing said.
 */
export function useFocusRefresh(when: () => boolean, closed?: () => void) {
  const { refresh } = useSettledRefresh();
  const back = useEffectEvent(async () => {
    if (!when()) return;
    const res = await fetch("/api/pos/session", { credentials: "same-origin", cache: "no-store" }).catch(() => null);
    // a press may have gone out while the answer was awaited
    if (!res || !when()) return;
    if (res.ok) return refresh();
    if (res.status !== 401) return;
    closed?.();
    window.dispatchEvent(new Event(CLOSED_EVENT));
  });
  useEffect(() => {
    const look = () => { void back(); };
    window.addEventListener("focus", look);
    return () => window.removeEventListener("focus", look);
  }, []);
}
