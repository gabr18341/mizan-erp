"use client";

import { useTranslations } from "next-intl";
import { createContext, useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { ReactNode, RefObject } from "react";
import { storedDateChanged } from "./doc-date";
import { Alert } from "@/components/ui/Alert";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { LiveStatus } from "@/components/ui/states";

// A draft page holds the editor and the actions side by side. While the editor shows edits that are not saved, the actions (send,
// carry out, ask for approval) would act on the STORED version: this scope tells them (I-1).
// The editor is keyed on the stored version (I-A), so a read that brings a new version (a save here, or one from another session)
// starts it again from what the server holds. If the editor then had edits that differ from the new stored content, they are gone:
// the scope says so instead of dropping them silently.
// What must outlast that remount lives here, outside the keyed editor (R3-1): the confirmation of my own save («حُفظت المسودة …»,
// shown by <DraftSavedNotice/>), and the request to give the item picker focus again once the re-read is in (round 3 minor 1).
type Report = (current: string, saved: string) => void;
type Refocus = "picker" | "status" | null;
type Scope = {
  dirty: boolean; report: Report; release: () => void;
  notice: string | null; setNotice: (message: string | null) => void;
  /** Where focus goes once my save's re-read is in (decided when the save succeeded, kept across the remount). */
  refocus: Refocus; requestRefocus: (to: Exclude<Refocus, null>) => void; refocused: () => void;
  /** The confirmation's status line, to scroll it into view and to focus it on a touch screen (M4-1). */
  statusRef: RefObject<HTMLParagraphElement | null>;
  /** The database refused the stored draft because of its DATE (post / send, from the actions); the open editor marks its date field with it. */
  dateRefusal: string | null; setDateRefusal: (message: string | null) => void;
};
const noop = () => {};
const Ctx = createContext<Scope>({ dirty: false, report: noop, release: noop, notice: null, setNotice: noop, refocus: null, requestRefocus: noop, refocused: noop, statusRef: { current: null }, dateRefusal: null, setDateRefusal: noop });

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
  const ui = useUiMessages();
  const [dirty, setDirty] = useState(false);
  const [discarded, setDiscarded] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [refocus, setRefocus] = useState<Refocus>(null);
  const [dateRefusal, setDateRefusal] = useState<string | null>(null);
  const statusRef = useRef<HTMLParagraphElement>(null);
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
  const requestRefocus = useCallback((to: Exclude<Refocus, null>) => setRefocus(to), []);
  const refocused = useCallback(() => setRefocus(null), []);
  const value = useMemo(() => ({ dirty, report, release, notice, setNotice, refocus, requestRefocus, refocused, statusRef, dateRefusal, setDateRefusal }), [dirty, report, release, notice, refocus, requestRefocus, refocused, dateRefusal]);
  return (
    <Ctx.Provider value={value}>
      <LeaveGuard when={dirty} messages={ui.leave} />
      {discarded ? <Alert tone="warning">{tc("editsDiscarded")}</Alert> : null}
      {children}
    </Ctx.Provider>
  );
}

/** The editor's side: the date refusal an action (post, send) got for the stored draft, and the way to drop it once the date is changed. */
export function useDateRefusal() {
  const { dateRefusal, setDateRefusal } = useContext(Ctx);
  return { text: dateRefusal ?? undefined, clear: () => { if (dateRefusal !== null) setDateRefusal(null); } };
}

/** The actions' side: report a refusal that is about the draft's date (null = none), so the open editor marks the date field. */
export const useReportDateRefusal = () => useContext(Ctx).setDateRefusal;

/**
 * The actions' side: when the stored draft comes back from a save with another date, the sentences about the old date (the post / send
 * refusal still shown beside the buttons) are stale: `clear` runs and the open editor's marker goes too.
 */
export function useClearOnDateSaved(storedDate: string | null | undefined, clear: () => void) {
  const { setDateRefusal } = useContext(Ctx);
  const seen = useRef(storedDate ?? null);
  useEffect(() => {
    if (!storedDateChanged(seen.current, storedDate)) return;
    seen.current = storedDate ?? null;
    setDateRefusal(null);
    clear();
    // a new stored date is the only trigger
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [storedDate]);
}

/** The actions' side: true while the draft on screen differs from the stored one. */
export const useDraftDirty = () => useContext(Ctx).dirty;

/** The editor's side: reports what it shows and what is saved (as signatures). */
export function useReportDraft(current: string, saved: string) {
  const { report, release } = useContext(Ctx);
  useEffect(() => { report(current, saved); }, [current, saved, report]);
  useEffect(() => release, [release]);
}

/** True when the page is driven by a mouse or trackpad (a scanner too): there, focusing the search box opens no on-screen keyboard. */
const finePointer = () => typeof window !== "undefined" && window.matchMedia?.("(pointer: fine)").matches === true;
const reducedMotion = () => typeof window !== "undefined" && window.matchMedia?.("(prefers-reduced-motion: reduce)").matches === true;

/**
 * The editor's side of its own save: `saved(message)` shows the confirmation (outside the editor, so the remount that the re-read
 * causes does not wipe it); `clear()` before a new attempt. Once the editor is not busy any more (the save and its re-read are done,
 * in this editor or in the one the re-read mounted), once (M4-1):
 * - focus returns to the item picker when the device has a fine pointer or the picker was the last field used before the save (the
 *   next scan lands there); otherwise (a touch phone) to the confirmation, so no keyboard opens. Focus is moved only if it is not
 *   somewhere else the person went meanwhile (the page body or inside the editor), and without scrolling;
 * - the confirmation is scrolled into view when it is outside the viewport (smoothly, unless reduced motion is asked for).
 */
export function useOwnSave(busy: boolean, picker: RefObject<HTMLInputElement | null>) {
  const { setNotice, refocus, requestRefocus, refocused, statusRef } = useContext(Ctx);
  // the last field used (buttons such as «احفظ المسودة» do not count) was the picker
  const pickerWasLast = useRef(false);
  useEffect(() => {
    const onFocusIn = (e: FocusEvent) => { if (!(e.target instanceof HTMLButtonElement)) pickerWasLast.current = e.target === picker.current; };
    document.addEventListener("focusin", onFocusIn);
    return () => document.removeEventListener("focusin", onFocusIn);
  }, [picker]);
  useEffect(() => {
    if (!refocus || busy) return;
    const status = statusRef.current;
    const box = picker.current;
    const active = document.activeElement;
    const editor = box?.closest("form");
    if (!active || active === document.body || (editor && editor.contains(active))) {
      if (refocus === "picker" && box && !box.disabled) box.focus({ preventScroll: true });
      else status?.focus({ preventScroll: true });
    }
    if (status && status.textContent) {
      const r = status.getBoundingClientRect();
      if (r.top < 0 || r.bottom > window.innerHeight) status.scrollIntoView({ block: "center", behavior: reducedMotion() ? "auto" : "smooth" });
    }
    refocused();
  }, [refocus, busy, picker, statusRef, refocused]);
  return useMemo(() => ({
    saved: (message: string) => { setNotice(message); requestRefocus(finePointer() || pickerWasLast.current ? "picker" : "status"); },
    clear: () => setNotice(null),
  }), [setNotice, requestRefocus]);
}

/** My own save's confirmation: place it next to the keyed editor, never inside it. Always mounted, so it is announced once. */
export function DraftSavedNotice() {
  const { notice, statusRef } = useContext(Ctx);
  return <LiveStatus statusRef={statusRef} focusable>{notice}</LiveStatus>;
}
