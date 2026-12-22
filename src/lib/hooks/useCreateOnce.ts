"use client";

import { useRef, useState } from "react";
import { recordedIn } from "@/lib/actions/recorded";
import type { Earlier } from "@/lib/actions/recorded";
import type { ActionResult } from "@/lib/actions/result";

type Answer = ActionResult<unknown> | undefined;
/** What is not known of a scope since its last answer: from when, under which names, with which contents, and what the form knew before. */
type Sent = { at: number; names: string[]; contents: string[]; known: Known[] } | undefined;
type Known = { id: string; name?: string };
/** `scope`: of whom the record is, when one form adds to several (a payroll line, a kind of record). `list`: the records of the kind on the screen, with their name when they are many: only those of a name that was sent go with the press. */
type Where = { scope?: string; list?: readonly Known[] };

/** The id an answer gives the record it made, whatever the RPC calls it; a barcode is its own. */
function madeId(data: unknown): string | undefined {
  if (typeof data === "string") return data;
  const d = (data ?? {}) as { id?: unknown; adjustment_id?: unknown; member_id?: unknown };
  const id = d.id ?? d.adjustment_id ?? d.member_id;
  return typeof id === "string" ? id : undefined;
}

/**
 * As useDocumentRequestId, for a create whose RPC takes no request id: `send(name, input)` is the input with what an earlier press of unknown
 * end was sent with (nothing while no answer was lost), so the server looks for the record that press made; `refused(res)` is asked with every
 * answer, a lost one too. A file of its own, so that a document form does not load it (the first-load budget).
 */
export function useCreateOnce() {
  const sent = useRef(new Map<string, Sent>());
  /** what was not known before the press now on its way */
  const before = useRef<{ scope: string; was: Sent }>({ scope: "", was: undefined });
  /** what this page recorded itself since it was opened */
  const mine = useRef<string[]>([]);
  const [earlier, setEarlier] = useState<Record<string, ActionResult<unknown> | undefined>>({});
  const [again, setAgain] = useState<ActionResult<unknown> | null>(null);
  return {
    /** the last press was the earlier one again, and is answered as recorded: the list's page says so */
    again,
    /** the earlier record a refusal named, of this scope alone */
    earlierOf: (scope = "") => earlier[scope] ?? null,
    send<P extends object>(name: string, input: P, { scope = "", list = [] }: Where = {}): P & { earlier?: Earlier } {
      setEarlier((m) => ({ ...m, [scope]: undefined }));
      setAgain(null);
      const was = sent.current.get(scope);
      const content = JSON.stringify(input);
      const n = name.trim();
      // the list as it was BEFORE the first lost press: read again since, it may hold the very record that press made
      const known = was?.known ?? [...list.map(({ id, name }) => ({ id, name })), ...mine.current.map((id) => ({ id }))];
      sent.current.set(scope, { at: was?.at ?? Date.now(), known, names: [...new Set([...(was?.names ?? []), ...(n ? [n] : [])])].slice(-20), contents: [...new Set([...(was?.contents ?? []), content])] });
      before.current = { scope, was };
      if (!was || was.names.length === 0) return input;
      const ids = known.filter((k: Known) => k.name === undefined || was.names.includes(k.name.trim())).map((k) => k.id).slice(-2000);
      return { ...input, earlier: { names: was.names, agoMs: Math.max(0, Date.now() - was.at), name: n, same: was.contents.length === 1 && was.contents[0] === content, known: ids } };
    },
    refused(res: Answer): boolean {
      // no answer, or the server had none from the database: this press may have made it too
      if (!res || (!res.ok && res.code === "UNKNOWN")) return false;
      const { scope, was } = before.current;
      const named = recordedIn(res) !== null;
      if (named) setEarlier((m) => ({ ...m, [scope]: res }));
      if (res.ok && (res.data as { replayed?: boolean } | null)?.replayed === true) setAgain(res);
      if (res.ok) mine.current.push(...[madeId(res.data)].filter((x) => x !== undefined));
      // recorded or named: settled. Refused for another reason: this press made nothing, what is not known of the presses before it stays
      sent.current.set(scope, res.ok || named ? undefined : was);
      return named;
    },
  };
}
/** What a manager holds and hands to its «add» dialog: the dialog is made anew at each opening, what a lost answer left is not forgotten. */
export type CreateOnce = ReturnType<typeof useCreateOnce>;
