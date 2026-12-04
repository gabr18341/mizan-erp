"use client";

import { useEffect, useRef, useState } from "react";
import { PENDING_STALL_MS, startStallTimer } from "./dialog-model";

/**
 * True once `active` (a request in flight) has lasted `ms` without ending (m3-5). `onStalled` runs at that moment, once per wait: the
 * caller marks the outcome as unknown there (the bulk price update locks its list). Back to false as soon as the request ends.
 */
export function usePendingStall(active: boolean, onStalled?: () => void, ms: number = PENDING_STALL_MS): boolean {
  const [stalled, setStalled] = useState(false);
  const callback = useRef(onStalled);
  useEffect(() => { callback.current = onStalled; });
  useEffect(() => {
    if (!active) return;
    const stop = startStallTimer(ms, () => { setStalled(true); callback.current?.(); });
    return () => { stop(); setStalled(false); };
  }, [active, ms]);
  return active && stalled;
}
