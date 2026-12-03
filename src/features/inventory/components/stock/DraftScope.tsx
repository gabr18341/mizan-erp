"use client";

import { useTranslations } from "next-intl";
import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { LiveStatus } from "@/components/ui/states";

// A draft page holds the editor and the actions side by side. While the editor shows edits that are not saved, the actions (send,
// carry out, ask for approval) would act on the STORED version: this scope tells them (I-1).
// The editor is keyed on the stored version (I-A), so a read that brings a new version (a save here, or one from another session)
// starts it again from what the server holds. If the editor then had edits that differ from the new stored content, they are gone:
// the scope says so instead of dropping them silently.
// What must outlast that remount lives here, outside the keyed editor (R3-1): the confirmation of my own save («حُفظت المسودة …»,
// shown by <DraftSavedNotice/>), and the request to give the item picker focus again once the re-read is in (round 3 minor 1).
type Report = (current: string, saved: string) => void;
type Scope = {
  dirty: boolean; report: Report; release: () => void;
  notice: string | null; setNotice: (message: string | null) => void;
  refocus: boolean; requestRefocus: () => void; refocused: () => void;
};
const noop = () => {};
const Ctx = createContext<Scope>({ dirty: false, report: noop, release: noop, notice: null, setNotice: noop, refocus: false, requestRefocus: noop, refocused: noop });

type Last = { version: string; current: string; saved: string } | null;

/**
 * Whether a report from a freshly keyed editor means unsaved edits were dropped: the version moved, the editor had edits
 * (what it showed differed from what was stored), and those edits are not what is stored now (after our own save they are).
 */
export function discardedEdits(last: Last, version: string, saved: string): boolean {
  return !!last && last.version !== version && last.current !== last.saved && last.current !== saved;
}

/**
 * Whether my save's confirmation still holds after a report: when the version moved, the new stored content must be what the editor
 * showed when I saved (my save); anything else came from another session, and the confirmation ends there.
 */
export function savedNoticeStays(last: Last, version: string, saved: string): boolean {
  return !last || last.version === version || last.current === saved;
}

export function DraftScope({ version, children }: { version: string; children: ReactNode }) {
  const tc = useTranslations("inventory.stock.common");
  const [dirty, setDirty] = useState(false);
  const [discarded, setDiscarded] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [refocus, setRefocus] = useState(false);
  const versionRef = useRef(version);
  // the version the editor's next report belongs to: layout effects run before every passive effect of the same commit
  useLayoutEffect(() => { versionRef.current = version; }, [version]);
  const last = useRef<Last>(null);
  const report = useCallback<Report>((current, saved) => {
    const d = discardedEdits(last.current, versionRef.current, saved);
    if (d) setDiscarded(true);
    else if (current !== saved) setDiscarded(false);
    // the next edit, or a version someone else saved, ends my confirmation
    if (current !== saved || !savedNoticeStays(last.current, versionRef.current, saved)) setNotice(null);
    last.current = { version: versionRef.current, current, saved };
    setDirty(current !== saved);
  }, []);
  // an editor that goes away (the draft was sent or cancelled) leaves nothing unsaved behind; `last` is kept for a remount
  const release = useCallback(() => setDirty(false), []);
  const requestRefocus = useCallback(() => setRefocus(true), []);
  const refocused = useCallback(() => setRefocus(false), []);
  const value = useMemo(() => ({ dirty, report, release, notice, setNotice, refocus, requestRefocus, refocused }), [dirty, report, release, notice, refocus, requestRefocus, refocused]);
  return (
    <Ctx.Provider value={value}>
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

/**
 * The editor's side of its own save: `saved(message)` shows the confirmation (outside the editor, so the remount that the re-read
 * causes does not wipe it) and asks for the picker's focus back; `clear()` before a new attempt. Once the editor is not busy any more
 * (the save and its re-read are done, in this editor or in the one the re-read mounted), `focus` is called once.
 */
export function useOwnSave(busy: boolean, focus: () => void) {
  const { setNotice, refocus, requestRefocus, refocused } = useContext(Ctx);
  useEffect(() => {
    if (refocus && !busy) { focus(); refocused(); }
  }, [refocus, busy, focus, refocused]);
  return useMemo(() => ({
    saved: (message: string) => { setNotice(message); requestRefocus(); },
    clear: () => setNotice(null),
  }), [setNotice, requestRefocus]);
}

/** My own save's confirmation: place it next to the keyed editor, never inside it. Always mounted, so it is announced once. */
export function DraftSavedNotice() {
  return <LiveStatus>{useContext(Ctx).notice}</LiveStatus>;
}
