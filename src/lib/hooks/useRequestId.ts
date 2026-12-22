"use client";

import { useRef, useState } from "react";
import { draftOf, recordedIn, requestConflict } from "@/lib/actions/recorded";
import type { ActionResult } from "@/lib/actions/result";

/** True when a failed result is the server's "this request id was used for different content" answer. */
export const isRequestConflict = requestConflict;

type Answer = ActionResult<unknown> | undefined;

/**
 * What an earlier press of this form recorded, as the server's answer says it (RecordedBefore shows it). It stays through every edit, since
 * the next press records a new document: only that press, or a success, takes it away.
 */
function useEarlier() {
  const [earlier, setEarlier] = useState<Extract<ActionResult<unknown>, { ok: false }> | null>(null);
  /** true = the answer names (or suspects) an earlier record: said, and nothing was recorded by this press */
  const said = (res: Answer): boolean => {
    if (!res || res.ok || !(requestConflict(res) || recordedIn(res))) return false;
    setEarlier(res);
    return true;
  };
  return { earlier, said, clear: () => setEarlier(null) };
}

/**
 * ONE request id for the document on the screen, whatever is edited (T007c, sales; here for every other form). After a lost answer the server
 * gives the first document back when nothing changed and says «conflict» when something did, where an id per content would record a second
 * document. A new id only once an answer has settled the old one: a success (`reset`) or a refusal that names it (`refused`).
 */
export function useDocumentRequestId() {
  const id = useRef<string | null>(null);
  const { earlier, said, clear } = useEarlier();
  return {
    earlier,
    /** the id this press sends */
    get(): string { clear(); return (id.current ??= crypto.randomUUID()); },
    reset() { id.current = null; },
    /** another document: a new id, and what was said of the last one goes */
    startOver() { clear(); id.current = null; },
    refused(res: Answer): boolean {
      if (!said(res)) return false;
      if (!draftOf(res)) id.current = null; // a draft kept for the form (a colleague changed it): still this document
      return true;
    },
  };
}
