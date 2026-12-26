"use client";

import { useRouter } from "next/navigation";
import { useCallback, useTransition } from "react";

/**
 * Reads the page again after an operation. `settling` is true until the server's new state is on the screen: the buttons of the page wait on it
 * and then follow that state. Never hide them behind a «done» of the component's own: it outlives the refresh, and the next step stays hidden
 * until the page is opened again (T014, defects 8 and 32).
 */
export function useSettledRefresh() {
  const router = useRouter();
  const [settling, start] = useTransition();
  const refresh = useCallback(() => start(() => router.refresh()), [router]);
  return { refresh, settling };
}
