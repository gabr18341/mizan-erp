"use client";

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import type { SetStateAction } from "react";

// A failure is said every time it happens (T014-2 fix 1, ruling 1). React does not draw a state again that is set to the same sentence, so a
// second identical refusal would change nothing on the screen, and nothing would be said once the person had closed the first note. The states
// that hold what a screen refuses are therefore kept here: each `set` is a new failure, and the messages drawn by that screen say it again.
let now = 0;
/** A failure has just been set in the state of a component around the one that asks (asked in an effect: children run theirs first). */
export const failing = () => now > 0;

const says = (v: unknown): boolean => (Array.isArray(v) ? v.length > 0 : typeof v === "object" && v !== null
  ? Object.values(v).some((x) => (typeof x === "object" ? says(x) : !!x)) : !!v);

/** Something that stands for the person: a note, a banner, a marked field, a dialog. */
const SAID = '[data-testid="note"], [role="alert"]:not(:empty), .mz-banner, [aria-invalid="true"], [data-wrong], dialog[open]';
/** Development only: an answer that refused and left nothing on the screen is a bug by definition. */
export function assertSaid(page: Pick<ParentNode, "querySelector">): boolean {
  if (page.querySelector(SAID)) return true;
  console.error("A refusal was not said: the screen shows no note, no message and no marked field (useErrorState, ErrorAlert).");
  return false;
}

/** `attempt` changes with every try and `failed` says how it ended: the messages under this component are said again. */
export function useAttempt(attempt: unknown, failed: boolean) {
  const layout = useRef<unknown>(undefined);
  // the layout effects of the whole tree run before its passive ones; the children's passive ones before this component's
  useLayoutEffect(() => {
    if (!failed || layout.current === attempt) return;
    layout.current = attempt;
    now++;
    return undefined;
  }, [attempt, failed]);
  const seen = useRef<unknown>(undefined);
  useEffect(() => {
    if (!failed || seen.current === attempt) return;
    seen.current = attempt;
    now = 0;
    if (process.env.NODE_ENV === "development") window.setTimeout(() => assertSaid(document), 500);
  }, [attempt, failed]);
}

/**
 * useState for what a screen refuses: a sentence, or an object with the sentence, its fields and the server's answer. Every `set` with a value is
 * a new failure; one with a function edits what stands (a field typed in clears its own mark) and is new only when nothing was refused before.
 */
export function useErrorState<T>(): readonly [T | undefined, (next: SetStateAction<T | undefined>) => void];
export function useErrorState<T>(initial: T | (() => T)): readonly [T, (next: SetStateAction<T>) => void];
export function useErrorState<T>(initial?: T | (() => T)) {
  const [box, setBox] = useState<{ v: T; n: number }>(() => ({ v: typeof initial === "function" ? (initial as () => T)() : initial as T, n: 0 }));
  useAttempt(box.n, says(box.v));
  const set = useCallback((next: SetStateAction<T>) => setBox((b) => {
    if (typeof next !== "function") return { v: next, n: b.n + 1 };
    const v = (next as (v: T) => T)(b.v);
    return { v, n: !says(b.v) && says(v) ? b.n + 1 : b.n };
  }), []);
  return [box.v, set] as const;
}
