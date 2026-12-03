"use client";

import { useTranslations } from "next-intl";
import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";

// A draft page holds the editor and the actions side by side. While the editor shows edits that are not saved, the actions (send,
// carry out, ask for approval) would act on the STORED version: this scope tells them (I-1).
// The editor is keyed on the stored version (I-A), so a read that brings a new version (a save here, or one from another session)
// starts it again from what the server holds. If the editor then had edits that differ from the new stored content, they are gone:
// the scope says so instead of dropping them silently.
type Report = (current: string, saved: string) => void;
const Ctx = createContext<{ dirty: boolean; report: Report; release: () => void }>({ dirty: false, report: () => {}, release: () => {} });

/**
 * Whether a report from a freshly keyed editor means unsaved edits were dropped: the version moved, the editor had edits
 * (what it showed differed from what was stored), and those edits are not what is stored now (after our own save they are).
 */
export function discardedEdits(last: { version: string; current: string; saved: string } | null, version: string, saved: string): boolean {
  return !!last && last.version !== version && last.current !== last.saved && last.current !== saved;
}

export function DraftScope({ version, children }: { version: string; children: ReactNode }) {
  const tc = useTranslations("inventory.stock.common");
  const [dirty, setDirty] = useState(false);
  const [discarded, setDiscarded] = useState(false);
  const versionRef = useRef(version);
  // the version the editor's next report belongs to: layout effects run before every passive effect of the same commit
  useLayoutEffect(() => { versionRef.current = version; }, [version]);
  const last = useRef<{ version: string; current: string; saved: string } | null>(null);
  const report = useCallback<Report>((current, saved) => {
    const d = discardedEdits(last.current, versionRef.current, saved);
    if (d) setDiscarded(true);
    else if (current !== saved) setDiscarded(false);
    last.current = { version: versionRef.current, current, saved };
    setDirty(current !== saved);
  }, []);
  // an editor that goes away (the draft was sent or cancelled) leaves nothing unsaved behind; `last` is kept for a remount
  const release = useCallback(() => setDirty(false), []);
  return (
    <Ctx.Provider value={{ dirty, report, release }}>
      {discarded ? <Alert tone="warning">{tc("editsDiscarded")}</Alert> : null}
      {children}
    </Ctx.Provider>
  );
}

/** The actions' side: true while the draft on screen differs from the stored one. */
export const useDraftDirty = () => useContext(Ctx).dirty;

/** The editor's side: reports what it shows and what is saved (as signatures). */
export function useReportDraft(current: string, saved: string) {
  const { report, release } = useContext(Ctx);
  useEffect(() => { report(current, saved); }, [current, saved, report]);
  useEffect(() => release, [release]);
}
