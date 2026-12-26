"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useCallback, useEffect, useEffectEvent, useState, useTransition } from "react";
import { Button } from "@/components/ui/Button";
import { useNotify } from "./useNotify";

/** how long the buttons wait for the page read again; then the page as it stands decides, and the person is told that it may be old */
const LATE_MS = 15_000;

/**
 * Reads the page again after an operation. `settling` is true until the server's new state is on the screen: the buttons of the page wait on it
 * and then follow that state. Never hide them behind a «done» of the component's own: it outlives the refresh, and the next step stays hidden
 * until the page is opened again (T014, defects 8 and 32). A refresh that fails loads the document again (Next's own fallback); one that never
 * answers ends the wait after 15 seconds with an orange note and a way to load the page again.
 */
export function useSettledRefresh() {
  const router = useRouter();
  const notify = useNotify();
  const t = useTranslations("common.notes");
  const [reading, start] = useTransition();
  const [late, setLate] = useState(false);
  const refresh = useCallback(() => { setLate(false); start(() => router.refresh()); }, [router]);
  const tooLate = useEffectEvent(() => {
    setLate(true);
    notify.warning(t("stale"), null, { key: "stale", action: <Button onClick={() => window.location.reload()}>{t("reload")}</Button> });
  });
  useEffect(() => {
    if (!reading) return;
    const id = window.setTimeout(tooLate, LATE_MS);
    return () => window.clearTimeout(id);
  }, [reading]);
  return { refresh, settling: reading && !late };
}
