"use client";

import { createContext, useContext, useEffect, useMemo, useRef } from "react";
import type { RefObject } from "react";
import { storedDateChanged } from "./doc-date";

// A draft page holds the editor and the actions side by side. While the editor shows edits that are not saved, the actions (send,
// carry out, ask for approval) would act on the STORED version: this scope tells them (I-1).
// The editor is keyed on the stored version (I-A), so a read that brings a new version (a save here, or one from another session)
// starts it again from what the server holds. If the editor then had edits that differ from the new stored content, they are gone:
// the scope says so instead of dropping them silently.
// What must outlast that remount lives here, outside the keyed editor (R3-1): the confirmation of my own save («حُفظت المسودة …»,
// shown by <DraftSavedNotice/>), and the request to give the item picker focus again once the re-read is in (round 3 minor 1).
// This module holds the scope's context and the hooks the editors and actions use; DraftScope.tsx the provider and the notice (an editor
// on a new document's page ships only this; nav N4a round 1).
export type Report = (current: string, saved: string) => void;
export type Refocus = "picker" | "status" | null;
export type Scope = {
  dirty: boolean; report: Report; release: () => void;
  notice: string | null; setNotice: (message: string | null) => void;
  /** Where focus goes once my save's re-read is in (decided when the save succeeded, kept across the remount). */
  refocus: Refocus; requestRefocus: (to: Exclude<Refocus, null>) => void; refocused: () => void;
  /** The confirmation's status line, to scroll it into view and to focus it on a touch screen (M4-1). */
  statusRef: RefObject<HTMLParagraphElement | null>;
  /** The database refused the stored draft because of its DATE (post / send, from the actions); the open editor marks its date field with it. */
  dateRefusal: string | null; setDateRefusal: (message: string | null) => void;
};
/** Above the window, below it, or under the sticky desktop bar, whose room is the root's scroll padding («auto»: none). */
export const outOfView = (r: { top: number; bottom: number }, height: number, keptAtTop: string) => r.top < (parseFloat(keptAtTop) || 0) || r.bottom > height;
const noop = () => {};
export const Ctx = createContext<Scope>({ dirty: false, report: noop, release: noop, notice: null, setNotice: noop, refocus: null, requestRefocus: noop, refocused: noop, statusRef: { current: null }, dateRefusal: null, setDateRefusal: noop });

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
      if (outOfView(r, window.innerHeight, getComputedStyle(document.documentElement).scrollPaddingTop)) status.scrollIntoView({ block: "center", behavior: reducedMotion() ? "auto" : "smooth" });
    }
    refocused();
  }, [refocus, busy, picker, statusRef, refocused]);
  return useMemo(() => ({
    saved: (message: string) => { setNotice(message); requestRefocus(finePointer() || pickerWasLast.current ? "picker" : "status"); },
    clear: () => setNotice(null),
  }), [setNotice, requestRefocus]);
}

