"use client";

import { useEffect, useState } from "react";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { CLOSED_EVENT, watchClosed } from "@/lib/actions/closed-watch";

const ClosedSessionDialog = lazyRetry(() => import("./ClosedSessionDialog").then((m) => m.ClosedSessionDialog));

/** Hears that a pressed form was refused because this device's session is over (T010), and shows the dialog over the page, which stays as it is. */
export function ClosedSession() {
  const [open, setOpen] = useState(false);
  useEffect(() => {
    const stop = watchClosed(window);
    const show = () => setOpen(true);
    window.addEventListener(CLOSED_EVENT, show);
    return () => { stop(); window.removeEventListener(CLOSED_EVENT, show); };
  }, []);
  return open ? <ClosedSessionDialog onClose={() => setOpen(false)} /> : null;
}
