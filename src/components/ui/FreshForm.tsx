"use client";

import { createContext, Fragment, useCallback, useContext, useLayoutEffect, useRef, useState } from "react";
import type { ReactNode } from "react";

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
  const [generation, setGeneration] = useState(0);
  const created = useRef(false);
  const shown = useRef(false);
  useLayoutEffect(() => {
    // the first run is the mount; a later run is the hidden page shown again
    if (shown.current && created.current) {
      created.current = false;
      setGeneration((g) => g + 1);
    }
    shown.current = true;
  }, []);
  const mark = useCallback(() => { created.current = true; }, []);
  return (
    <Created.Provider value={mark}>
      <Fragment key={generation}>{children}</Fragment>
    </Created.Provider>
  );
}
