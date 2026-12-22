"use client";

import { useRef, useState } from "react";
import { recordedIn, requestConflict } from "@/lib/actions/recorded-read";
import type { ActionResult } from "@/lib/actions/result";

type Answer = ActionResult<unknown> | undefined;

/** This answer is an earlier press's: the record was made then, and nothing by this one («مسجّل من قبل»). */
export const replayed = (res: Answer): boolean => !!res?.ok && (res.data as { replayed?: boolean } | null)?.replayed === true;

/**
 * As useDocumentRequestId, for the records that are no documents: ONE request id for the record on the screen, whatever is edited, until an answer
 * settles it. `scope`: of whom the record is, when one form adds to several (a payroll line, a kind of record): each has an id of its own.
 * A file of its own, so that a document form does not load it (the first-load budget).
 */
export function useCreateOnce() {
  const ids = useRef(new Map<string, string>());
  const [earlier, setEarlier] = useState<Record<string, Answer>>({});
  return {
    /** the record a refusal named, of this scope alone */
    earlierOf: (scope = "") => earlier[scope] ?? null,
    /** he took the record that was named */
    settle: () => setEarlier({}),
    /** what this press sends: the input with the id of its record */
    send<P extends object>(input: P, scope = ""): P & { requestId: string } {
      setEarlier((m) => ({ ...m, [scope]: undefined }));
      const requestId = ids.current.get(scope) ?? crypto.randomUUID();
      ids.current.set(scope, requestId);
      return { ...input, requestId };
    },
    /** asked with every answer, a lost one too: true = it names a record made under this id, and nothing was recorded now */
    refused(res: Answer, scope = ""): boolean {
      const named = !!res && !res.ok && (requestConflict(res) || recordedIn(res) !== null);
      if (named) setEarlier((m) => ({ ...m, [scope]: res }));
      // recorded, or named: the next press is another record. No answer, or a refusal: nothing is known to be kept under the id, so it stays
      if (res?.ok || named) ids.current.delete(scope);
      return named;
    },
  };
}
/** What a manager holds and hands to its «add» dialog: the dialog is made anew at each opening, the id of what was sent is not forgotten. */
export type CreateOnce = ReturnType<typeof useCreateOnce>;
