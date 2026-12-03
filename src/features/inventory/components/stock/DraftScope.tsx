"use client";

import { createContext, useContext, useEffect, useState } from "react";
import type { ReactNode } from "react";

// A draft page holds the editor and the actions side by side. While the editor shows edits that are not saved, the actions (send,
// carry out, ask for approval) would act on the STORED version: this scope tells them (I-1). After a save the page is read again and
// the editor's saved content catches up, so the actions come back on the content the server holds (and its new version).
const Ctx = createContext<{ dirty: boolean; setDirty: (d: boolean) => void }>({ dirty: false, setDirty: () => {} });

export function DraftScope({ children }: { children: ReactNode }) {
  const [dirty, setDirty] = useState(false);
  return <Ctx.Provider value={{ dirty, setDirty }}>{children}</Ctx.Provider>;
}

/** The actions' side: true while the draft on screen differs from the stored one. */
export const useDraftDirty = () => useContext(Ctx).dirty;

/** The editor's side: reports whether what it shows differs from what is saved. */
export function useReportDirty(dirty: boolean) {
  const { setDirty } = useContext(Ctx);
  useEffect(() => { setDirty(dirty); }, [dirty, setDirty]);
  useEffect(() => () => setDirty(false), [setDirty]);
}
