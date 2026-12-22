"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import type { ComponentType, ReactNode } from "react";
import { Banner } from "./Banner";
import { Button } from "./Button";

/**
 * A part of a page fetched when it is first needed (bundle budget), that never takes the page down (nav N1 review N1): on Sudan's
 * unstable lines the fetch can fail; then the part shows «تعذّر تحميل هذا الجزء» with «أعد المحاولة» in its place and the page keeps its
 * state (a form's typed lines). `preload()` fetches it in the background once the page is ready, so it is usually there before it is
 * needed. A failed fetch is forgotten, so the next try (or the retry button) fetches again.
 * `fallback` (optional, never passed to the part): what shows while the part loads, and under the retry box after a failure, e.g. a draft's
 * lines read-only (nav N4a re-review N2: a draft editor's chunk that fails never takes the document page down to the root error page).
 */
export function lazyRetry<P extends object>(load: () => Promise<ComponentType<P>>): ComponentType<P & { fallback?: ReactNode }> & { preload: () => void } {
  let loaded: ComponentType<P> | null = null;
  let loading: Promise<ComponentType<P>> | null = null;
  const get = () => (loading ??= load().then((C) => (loaded = C), (e: unknown) => {
    loading = null; // forgotten: the next try fetches again
    throw e;
  }));
  function Loaded({ fallback = null, ...rest }: P & { fallback?: ReactNode }) {
    const props = rest as unknown as P;
    const [Part, setPart] = useState<ComponentType<P> | null>(() => loaded);
    const [failed, setFailed] = useState(false);
    useEffect(() => {
      if (Part || failed) return;
      let live = true;
      get().then((C) => { if (live) setPart(() => C); }, () => { if (live) setFailed(true); });
      return () => { live = false; };
    }, [Part, failed]);
    if (Part) return <Part {...props} />;
    return failed ? <><LoadFailed onRetry={() => setFailed(false)} />{fallback}</> : fallback;
  }
  return Object.assign(Loaded, { preload: () => void get().catch(() => {}) });
}

function LoadFailed({ onRetry }: { onRetry: () => void }) {
  const t = useTranslations("ui.lazy");
  return <Banner tone="warn" action={<Button type="button" variant="ghost" onClick={onRetry}>{t("retry")}</Button>}>{t("failed")}</Banner>;
}
