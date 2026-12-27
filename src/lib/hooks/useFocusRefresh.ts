"use client";

import { useEffect, useEffectEvent } from "react";
import { useSettledRefresh } from "./useSettledRefresh";

/** Reads the page again when the person comes back to it, while `when` says so: a colleague may have changed what it shows. What is typed on it stays. */
export function useFocusRefresh(when: () => boolean) {
  const { refresh } = useSettledRefresh();
  const back = useEffectEvent(() => { if (when()) refresh(); });
  useEffect(() => {
    const look = () => back();
    window.addEventListener("focus", look);
    return () => window.removeEventListener("focus", look);
  }, []);
}
