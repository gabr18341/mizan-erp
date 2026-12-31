"use client";

import { useEffect, useState } from "react";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { CLOSED_EVENT, unanswered, watchClosed } from "@/lib/actions/closed-watch";

const ClosedSessionDialog = lazyRetry(() => import("./ClosedSessionDialog").then((m) => m.ClosedSessionDialog));

/** Hears that a pressed form was refused because this device's session is over (T010), and shows the dialog over the page, which stays as it is (or says that it did not). */
export function ClosedSession() {
  const [open, setOpen] = useState<{ lost: boolean; maybeSaved: boolean } | null>(null);
  useEffect(() => {
    const stop = watchClosed(window);
    // told by the listener, or by a page that asked for the session itself (useFocusRefresh.ts), which adds nothing
    const show = (e: Event) => { const d = (e as CustomEvent<{ lost: boolean; maybeSaved?: boolean } | undefined>).detail; setOpen({ lost: d?.lost ?? false, maybeSaved: d?.maybeSaved ?? unanswered() }); };
    window.addEventListener(CLOSED_EVENT, show);
    return () => { stop(); window.removeEventListener(CLOSED_EVENT, show); };
  }, []);
  return open ? <ClosedSessionDialog {...open} onClose={() => setOpen(null)} /> : null;
}
