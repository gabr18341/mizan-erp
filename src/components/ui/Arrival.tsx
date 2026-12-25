"use client";

import { useEffect, useRef } from "react";
import type { ReactNode } from "react";

/**
 * The answer to a press, where it was pressed: when it appears it takes the focus (a screen reader starts reading it, the keyboard goes on from it) and comes into
 * view if it is not. Give it a new `key` for a new answer.
 */
export function Arrival({ children, testId = "arrival" }: { children: ReactNode; testId?: string }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    el.focus({ preventScroll: true });
    const box = el.getBoundingClientRect();
    if (box.top < 72 || box.bottom > window.innerHeight - 88) el.scrollIntoView({ block: box.height > window.innerHeight * 0.7 ? "start" : "center" });
  }, []);
  return <div ref={ref} tabIndex={-1} data-testid={testId} className="mz-invitation-answer">{children}</div>;
}
