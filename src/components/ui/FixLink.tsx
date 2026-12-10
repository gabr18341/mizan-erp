"use client";

import { lazy, Suspense } from "react";
import type { ActionResult } from "@/lib/actions/result";
import type { FixRef } from "@/lib/nav/fix-links";

// The fix actions (nav round N3) are fetched when a message that needs one is on screen, never with the page (bundle budget): this
// wrapper holds no map. On an unstable line a failed fetch shows no button and never breaks the page: the sentence still says what to do.
const Lazy = lazy(() => import("./FixAction").then((m) => ({ default: m.FixAction }), () => ({ default: () => null })));

/** The fix of a message: named (`fix`), or the server's refusal the message says (`refusal`, carried with the error as data). */
export function FixLink({ fix, refusal }: { fix?: FixRef | null; refusal?: ActionResult<unknown> | null }) {
  if (!fix && (!refusal || refusal.ok)) return null;
  return <Suspense fallback={null}><Lazy fix={fix} refusal={refusal} /></Suspense>;
}
