"use client";

import { useRef, useState } from "react";
import { recordedIn, requestConflict } from "@/lib/actions/recorded";
import type { ActionResult } from "@/lib/actions/result";

/** True when a failed result is the server's "this request id was used for different content" answer. */
export const isRequestConflict = requestConflict;

export type Answer = ActionResult<unknown> | undefined;

/**
 * What an earlier press of this form recorded, as the server's answer says it (RecordedBefore shows it). It stays through every edit, since
 * the next press records a new document: only that press, or a success, takes it away. Shared with useCreateOnce, which is a file of its own so
 * that a document form does not load it (the first-load budget).
 */
export function useEarlier() {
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
    refused(res: Answer): boolean {
      if (!said(res)) return false;
      id.current = null;
      return true;
    },
  };
}

/** The per-content key of the forms not moved yet to useDocumentRequestId (removed with the last of them). */
export function useRequestId() {
  const keys = useRef<Map<string, string>>(new Map());
  return {
    forAttempt(signature: string): string {
      let id = keys.current.get(signature);
      if (id === undefined) {
        id = crypto.randomUUID();
        keys.current.set(signature, id);
      }
      return id;
    },
    reset() {
      keys.current = new Map();
    },
  };
}
