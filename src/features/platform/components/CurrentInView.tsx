"use client";

import { useEffect, useRef } from "react";
import type { ReactNode } from "react";
import { Stack } from "@/components/ui/layout";

/** Tabs that scroll sideways on a phone, with the current one brought into the strip. Only the strip moves, never the page (it may stand at #requests). */
export function CurrentInView({ current, children }: { current: string; children: ReactNode }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const tab = ref.current?.querySelector<HTMLElement>('[aria-current="page"]'), strip = tab?.parentElement;
    if (!tab || !strip) return;
    const at = tab.getBoundingClientRect(), box = strip.getBoundingClientRect();
    if (at.left < box.left || at.right > box.right) strip.scrollBy({ left: (at.left + at.right - box.left - box.right) / 2 });
  }, [current]);
  return <Stack ref={ref}>{children}</Stack>;
}
