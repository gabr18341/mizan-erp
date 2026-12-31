"use client";

import { useEffect, useState } from "react";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { CLOSED_EVENT, watchClosed } from "@/lib/actions/closed-watch";

const ClosedSessionDialog = lazyRetry(() => import("./ClosedSessionDialog").then((m) => m.ClosedSessionDialog));

/** Hears that a pressed form was refused because this device's session is over (T010), and shows the dialog over the page, which stays as it is (or says that it did not). */
export function ClosedSession() {
  const [open, setOpen] = useState<{ lost: boolean } | null>(null);
  useEffect(() => {
    const stop = watchClosed(window);
    const show = (e: Event) => setOpen((e as CustomEvent<{ lost: boolean }>).detail);
    window.addEventListener(CLOSED_EVENT, show);
    return () => { stop(); window.removeEventListener(CLOSED_EVENT, show); };
  }, []);
  return open ? <ClosedSessionDialog lost={open.lost} onClose={() => setOpen(null)} /> : null;
}
