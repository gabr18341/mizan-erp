"use client";

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import type { SetStateAction } from "react";

// A failure is said every time it happens (T014-2 fix 1, ruling 1). React does not draw a state again that is set to the same sentence, so a
// second identical refusal would change nothing on the screen, and nothing would be said once the person had closed the first note. The states
// that hold what a screen refuses are therefore kept here: each `set` is a new failure, and its message is said again (not the others that stand: what the person closed stays closed).
/** The failures set in this render, and the messages asked about them (in effects: the children run theirs before the owner of the state). */
let round: { set: number; what: unknown[]; found: boolean; others: (() => void)[] } | null = null;
/** A failure has just been set in the state of a component around the one that asks. */
export const failing = () => round !== null;

/** Does this failure hold that sentence, or that very answer? */
const holds = (v: unknown, text: unknown, answer: unknown, depth = 0): boolean => (typeof v === "string" ? v !== "" && v === text
  : typeof v === "object" && v !== null && depth < 4 && ((!!answer && v === answer) || Object.values(v).some((x) => holds(x, text, answer, depth + 1))));
/**
 * A message that stands while something fails: said again when it is the one that failed. What the state holds is compared; when it is a
 * code that the screen words itself, every message that stands is said. A message drawn by this very failure counts as found.
 */
export function saidOf(text: unknown, answer: unknown, again: (() => void) | null) {
  if (!round) return;
  if (!again) round.found = true;
  else if (round.what.some((v) => holds(v, text, answer))) { round.found = true; again(); } else round.others.push(again);
}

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

/** `attempt` changes with every try, `failed` says how it ended and `what` with what: its message under this component is said again. */
export function useAttempt(attempt: unknown, failed: boolean, what: unknown) {
  const layout = useRef<unknown>(undefined);
  // the layout effects of the whole tree run before its passive ones; the children's passive ones before this component's
  useLayoutEffect(() => {
    if (!failed || layout.current === attempt) return;
    layout.current = attempt;
    round ??= { set: 0, what: [], found: false, others: [] };
    round.set++;
    round.what.push(what);
    // eslint-disable-next-line react-hooks/exhaustive-deps -- read once for each attempt
  }, [attempt, failed]);
  const seen = useRef<unknown>(undefined);
  useEffect(() => {
    if (!failed || seen.current === attempt) return;
    seen.current = attempt;
    if (round && --round.set === 0) {
      const { found, others, what } = round;
      round = null;
      // an object names its sentence or its fields itself; a code, or no answer at all, is worded by the screen
      if (!found && what.some((v) => typeof v !== "object")) others.forEach((again) => again());
    }
    if (process.env.NODE_ENV === "development") window.setTimeout(() => assertSaid(document), 500);
  }, [attempt, failed]);
}

/**
 * useState for what a screen refuses: a sentence, or an object with the sentence, its fields and the server's answer. Every `set` with a value is
 * a new failure; one with a function edits what stands (a field typed in clears its own mark) and is new only when nothing was refused before.
 */
export function useErrorState<T>(): readonly [T | undefined, (next: SetStateAction<T | undefined>) => void];
/** `refuses`: for a state that is not always a refusal (the phases of an import): when it is one. */
export function useErrorState<T>(initial: T | (() => T), refuses?: (v: T) => boolean): readonly [T, (next: SetStateAction<T>) => void];
export function useErrorState<T>(initial?: T | (() => T), refuses: (v: T) => boolean = says) {
  const [box, setBox] = useState<{ v: T; n: number }>(() => ({ v: typeof initial === "function" ? (initial as () => T)() : initial as T, n: 0 }));
  useAttempt(box.n, refuses(box.v), box.v);
  const set = useCallback((next: SetStateAction<T>) => setBox((b) => {
    if (typeof next !== "function") return { v: next, n: b.n + 1 };
    const v = (next as (v: T) => T)(b.v);
    return { v, n: !says(b.v) && says(v) ? b.n + 1 : b.n };
  }), []);
  return [box.v, set] as const;
}
