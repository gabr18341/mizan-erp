"use client";

import { useRef } from "react";
import type { Earlier } from "@/lib/actions/recorded";
import { useEarlier } from "./useRequestId";
import type { Answer } from "./useRequestId";

/**
 * As useDocumentRequestId, for a create whose RPC takes no request id: `before(name)` goes with the press (undefined while no answer was lost), so the server
 * looks for the record an earlier press made under one of those names; `refused(res)` is asked with every answer, a lost one too.
 */
export function useCreateOnce() {
  type Sent = { at: number; names: string[] } | undefined;
  /** what is not known, per scope */
  const sent = useRef(new Map<string, Sent>());
  /** what was not known before the press now on its way */
  const before = useRef<{ scope: string; was: Sent }>({ scope: "", was: undefined });
  const { earlier, said, clear } = useEarlier();
  return {
    earlier,
    /** `scope`: of whom the record is, when one form adds to several (an employee, a payroll line): what is not known of one is kept while others are added to */
    before(name: string, scope = ""): Earlier | undefined {
      clear();
      const was = sent.current.get(scope);
      const out = was && was.names.length > 0 ? { names: [...was.names], agoMs: Math.min(86_400_000, Math.max(0, Date.now() - was.at)) } : undefined;
      const n = name.trim();
      sent.current.set(scope, { at: was?.at ?? Date.now(), names: [...new Set([...(was?.names ?? []), ...(n ? [n] : [])])].slice(-20) });
      before.current = { scope, was };
      return out;
    },
    refused(res: Answer): boolean {
      if (!res) return false; // no answer: this press may have made it too
      const named = said(res);
      // recorded or named: settled. Refused for another reason: this press made nothing, what is not known of the presses before it stays
      sent.current.set(before.current.scope, res.ok || named ? undefined : before.current.was);
      return named;
    },
  };
}
/** What a manager holds and hands to its «add» dialog: the dialog is made anew at each opening, what a lost answer left is not forgotten. */
export type CreateOnce = ReturnType<typeof useCreateOnce>;
