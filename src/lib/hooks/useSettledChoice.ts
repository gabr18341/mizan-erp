"use client";

import { useState } from "react";

/**
 * A money form's box or branch (T007c). Until something is typed it follows `fallback` (the shell's branch, the party's currency). Once an
 * amount is typed it is settled: nothing but the person's own choice moves it, or 500 typed on a pound box would become 500 dollars, and a
 * retry after a lost answer, on another box, would be a second payment under a new request id.
 */
export function useSettledChoice(fallback: string, /** the form opens with an amount already in it */ settled = false) {
  const [kept, setKept] = useState<{ value: string; byHand: boolean } | null>(settled ? { value: fallback, byHand: false } : null);
  const value = kept?.value ?? fallback;
  return {
    value,
    /** the person chose */
    choose: (v: string) => setKept({ value: v, byHand: true }),
    /** an amount was edited, or the form is being sent: what is shown stays (a choice made in the same event wins) */
    settle: () => setKept((k) => k ?? { value, byHand: false }),
    /** recorded, and the same form goes on for the next one: follow again, unless the person chose */
    release: () => setKept((k) => (k?.byHand ? k : null)),
    /** the next blank form (the document is recorded, or its dialog closed): the default again, a choice by hand included */
    reset: () => setKept(null),
    /** the party changed and the value no longer fits: follow again, or with an amount typed ask for a choice ("") instead of moving it */
    refit: (amountTyped: boolean) => setKept(amountTyped ? { value: "", byHand: false } : null),
    kept: kept?.value ?? null,
  };
}
