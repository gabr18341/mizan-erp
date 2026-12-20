"use client";

import { createContext, Fragment, useCallback, useContext, useLayoutEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { FRESH_START, markCreated, shownAgain } from "./fresh-form-model";
import type { FreshState } from "./fresh-form-model";

/**
 * A «new record» form that opens empty on its next visit (T005 final fix wave 2). Next keeps a visited page alive but hidden
 * (cacheComponents / Activity): without this, «جديد» after a save showed the last record — its lines, its pending buttons, or, for an
 * advance, its employee and amount under a fresh request id, so a second press recorded a second advance.
 *
 * The form calls `useFormCreated()()` after a successful create. When the hidden page is shown again (Activity runs its layout effects
 * again), the boundary remounts the form with a new key before paint: every state, the request id included, starts over.
 */
const Created = createContext<() => void>(() => {});

/** Call the returned function after a successful create: the next visit of this page opens the form empty. */
export function useFormCreated(): () => void {
  return useContext(Created);
}

export function FreshForm({ children }: { children: ReactNode }) {
  const state = useRef<FreshState>(FRESH_START);
  const [generation, setGeneration] = useState(0);
  useLayoutEffect(() => {
    // the first run is the mount; a later run is the hidden page shown again (fresh-form-model.ts decides)
    state.current = shownAgain(state.current);
    setGeneration(state.current.generation);
  }, []);
  const mark = useCallback(() => { state.current = markCreated(state.current); }, []);
  return (
    <Created.Provider value={mark}>
      <Fragment key={generation}>{children}</Fragment>
    </Created.Provider>
  );
}
