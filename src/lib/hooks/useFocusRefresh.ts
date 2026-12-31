"use client";

import { useEffect, useEffectEvent, useState } from "react";
import { CLOSED_EVENT } from "@/lib/actions/closed-watch";
import { ASK_WITHIN, sessionAsk } from "@/lib/actions/session-ask";
import { useSettledRefresh } from "./useSettledRefresh";

/**
 * Reads the page again when the person comes back to it, while `when` says so: a colleague may have changed what it shows. What is typed on it stays. So the session is
 * asked for first: without one the read would leave for the sign-in page with everything typed. When it is over nothing is read, `closed` is told, and the dialog of a
 * pressed form says it (ClosedSession.tsx). Not known (no answer, Supabase Auth is busy): nothing is read, and nothing said. The question is cut like the dialog's
 * (session-ask.ts): its answer takes a dead session's cookie away, and may not come once the person is signing in elsewhere.
 */
export function useFocusRefresh(when: () => boolean, closed?: () => void) {
  const { refresh } = useSettledRefresh();
  const [session] = useState(() => sessionAsk());
  const back = useEffectEvent(async () => {
    if (!when()) return;
    const state = await session.state(ASK_WITHIN);
    // a press may have gone out while the answer was awaited
    if (state === "unknown" || !when()) return;
    if (state === "in") return refresh();
    closed?.();
    window.dispatchEvent(new Event(CLOSED_EVENT));
  });
  useEffect(() => {
    const look = () => { void back(); };
    const left = () => { if (document.visibilityState !== "visible") session.drop(); };
    window.addEventListener("focus", look);
    document.addEventListener("visibilitychange", left);
    return () => { session.drop(); window.removeEventListener("focus", look); document.removeEventListener("visibilitychange", left); };
  }, [session]);
}
