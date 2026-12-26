"use client";

import { useCallback } from "react";
import type { ActionResult } from "@/lib/actions/result";
import { useErrorState } from "./useErrorState";

/**
 * A screen's error sentence together with the server's refusal it says (nav N3, review m-1): the fix action travels with the error as
 * data. `setError(text)` alone clears the refusal (a sentence of the screen's own); `setError(text, res)` keeps the server's answer.
 */
export function useRefusalError(initial: string | null = null) {
  const [state, set] = useErrorState<{ text: string | null; refusal: ActionResult<unknown> | null }>({ text: initial, refusal: null });
  const setError = useCallback((text: string | null, refusal?: ActionResult<unknown> | null) => {
    set({ text, refusal: text && refusal && !refusal.ok ? refusal : null });
  }, [set]);
  return [state.text, setError, state.refusal] as const;
}
