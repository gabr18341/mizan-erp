"use client";

import { lazy, Suspense } from "react";
import type { ComponentProps } from "react";
import { notedResult } from "@/lib/nav/fix-note";
import type { FixAction as FixActionType } from "./FixAction";

// The fix actions (nav round N3) are fetched when a message that needs one is on screen, never with the page (bundle budget). On an
// unstable line a failed fetch shows no button and never breaks the page: the sentence still says what to do and where.
const Lazy = lazy(() => import("./FixAction").then((m) => ({ default: m.FixAction }), () => ({ default: () => null })));

/** FixAction, loaded on demand. With `message`, only when the error hook noted a refusal under that sentence. */
export function FixLink(props: ComponentProps<typeof FixActionType>) {
  if (!props.fix && !notedResult(props.message)) return null;
  return <Suspense fallback={null}><Lazy {...props} /></Suspense>;
}
